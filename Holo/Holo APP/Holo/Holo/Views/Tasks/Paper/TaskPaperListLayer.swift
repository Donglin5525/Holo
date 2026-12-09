//
//  TaskPaperListLayer.swift
//  Holo
//
//  R4 纸感任务列表层：结论句 + 时间段/清单分组 + 勾选圈行 + 左滑三格 +
//  已完成折叠组 + 稀疏态（仅 1 件）+ 全部完成收尾态（含明天预览）。
//

import SwiftUI

struct TaskPaperListLayer: View {
    @ObservedObject var model: TaskExperienceViewModel
    let repository: TodoRepository
    let actions: TaskRowActionHandlers
    let onCreateTask: () -> Void
    let onScrollProxyReady: (ScrollViewProxy) -> Void

    @State private var activeSwipeID: UUID? = nil
    @State private var completedExpanded = false
    @State private var quickPostponeUndo: QuickPostponeUndo? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct QuickPostponeUndo: Equatable {
        let id = UUID()
        let taskID: UUID
        let oldDueDate: Date?
        let oldIsAllDay: Bool
    }

    private var isTodayScope: Bool { model.scope == .todayDue }

    private var heroKind: TaskPaperHeroKind {
        switch model.scope {
        case .todayDue: return .today
        case .allUncompleted: return .allUncompleted
        case .overdue: return .overdue
        case .inbox: return .inbox
        case .list: return .list
        case .completed, .archived: return .history
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                ScrollViewReader { proxy in
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if model.isLoading {
                            loadingSkeleton
                        } else if model.scope.isHistorical {
                            historicalSection
                        } else if isTodayScope {
                            todaySection
                        } else {
                            generalSection
                        }
                    }
                    .padding(.horizontal, HoloSpacing.page)
                    .padding(.top, HoloSpacing.xs)
                    .padding(.bottom, 108)
                    .onAppear { onScrollProxyReady(proxy) }
                    .onChange(of: model.locateTaskID) { _, newValue in
                        guard let id = newValue else { return }
                        withAnimation(reduceMotion ? nil : HoloAnimation.smooth) {
                            proxy.scrollTo("task-\(id.uuidString)", anchor: .center)
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                            if model.locateTaskID == id {
                                model.locateTaskID = nil
                            }
                        }
                    }
                }
            }
            // 切换维度（如全部未完成 → 已过期）强制重置滚动与 LazyVStack 缓存，确保内容一帧即出、无需刷新屏幕
            .id(model.scope)
            .onChange(of: model.scope) { _, _ in
                activeSwipeID = nil
                completedExpanded = false
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 6).onChanged { _ in
                    if activeSwipeID != nil {
                        withAnimation(reduceMotion ? nil : HoloAnimation.quick) {
                            activeSwipeID = nil
                        }
                    }
                }
            )

            if let undo = quickPostponeUndo {
                quickPostponeBanner(undo)
                    .padding(.horizontal, HoloSpacing.lg)
                    .padding(.bottom, 82)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    // MARK: - 今天范围（时间段分组 + 稀疏态 + 收尾态 + 已完成折叠组）

    @ViewBuilder
    private var todaySection: some View {
        let displayMembers = model.paperTodayDisplayMembers
        let activeMembers = displayMembers.filter { !model.isCompletionInFlight($0.id) }
        let overdueCount = activeMembers.filter { $0.isOverdue(asOf: model.now, calendar: model.calendar) }.count
        let completedToday = model.completedTodayMembers
        let urgentID = TaskPaperListLogic.urgentTaskID(in: activeMembers, now: model.now, calendar: model.calendar)

        if displayMembers.isEmpty {
            if !completedToday.isEmpty {
                allDoneClosingView(completedToday: completedToday)
            } else {
                emptyQuietState
            }
        } else {
            if let segments = TaskPaperListLogic.hero(
                kind: .today,
                remaining: activeMembers.count,
                overdue: overdueCount,
                completedToday: completedToday.count
            ) {
                verdictView(segments)
            }

            if displayMembers.count == 1, let only = displayMembers.first {
                // 最惨稀疏态（原型 A·3：仅 1 件，隐藏分组头，顶线加强）
                HoloHairlineDivider()
                    .overlay(Color.holoRuleStrong.frame(height: 0.5))
                    .padding(.top, 20)
                paperRow(
                    only,
                    context: .todayGroup,
                    urgentID: urgentID,
                    compactSingle: true,
                    isHistory: false
                )
                HoloHairlineDivider()

                VStack(alignment: .leading, spacing: 6) {
                    Text(String(localized: "其余的时间是你自己的。"))
                    Text(String(localized: "想到什么，点右下角记一下。"))
                }
                .font(.holoEditorialSerifFixed(size: 15.5))
                .lineSpacing(8)
                .foregroundStyle(Color.holoInkSoft)
                .padding(.top, 34)
            } else {
                let buckets = TaskPaperListLogic.groups(displayMembers, now: model.now, calendar: model.calendar)
                ForEach(buckets, id: \.bucket.id) { item in
                    bucketHeader(item.bucket.title, strongRule: true)
                    VStack(spacing: 0) {
                        ForEach(item.members) { member in
                            paperRow(
                                member,
                                context: .todayGroup,
                                urgentID: urgentID,
                                compactSingle: false,
                                isHistory: false
                            )
                            HoloHairlineDivider()
                        }
                    }
                    .animation(reduceMotion ? nil : HoloAnimation.smooth, value: item.members.map(\.id))
                }
            }

            if !completedToday.isEmpty {
                completedTodayFold(completedToday)
            }
        }
    }

    // MARK: - 其他活动范围（全部 / 逾期 / 收件箱 / 清单）

    @ViewBuilder
    private var generalSection: some View {
        let groups = model.listGroups
        let activeCount = model.activeMembers.count
        let overdueCount = model.activeMembers.filter { $0.isOverdue(asOf: model.now, calendar: model.calendar) }.count
        let completedToday = model.completedTodayMembers
        let urgentID = TaskPaperListLogic.urgentTaskID(in: model.activeMembers, now: model.now, calendar: model.calendar)

        if groups.isEmpty {
            if model.scope == .allUncompleted && !completedToday.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(String(localized: "手头的事，\n都放下了。"))
                        .font(.holoEditorialSerifFixed(size: 22))
                        .lineSpacing(10)
                        .foregroundStyle(Color.holoInkDeep)
                        .padding(.top, 60)
                }
                completedTodayFold(completedToday)
            } else {
                emptyQuietState
            }
        } else {
            if let segments = TaskPaperListLogic.hero(
                kind: heroKind,
                remaining: activeCount,
                overdue: overdueCount,
                completedToday: completedToday.count
            ) {
                verdictView(segments)
            }

            let omitHeader: Bool = {
                switch model.scope {
                case .inbox, .list: return true
                default: return false
                }
            }()

            if omitHeader {
                HoloHairlineDivider()
                    .padding(.top, 16)
            }

            ForEach(groups) { group in
                if !omitHeader {
                    let count = group.members.filter { !model.isCompletionInFlight($0.id) }.count
                    bucketHeader(
                        "\(group.title) · \(count)",
                        strongRule: true,
                        dotColor: TaskPaperListColor.resolve(listID: group.listID, colorHex: group.colorHex)
                    )
                }
                VStack(spacing: 0) {
                    ForEach(group.members) { member in
                        paperRow(
                            member,
                            context: .general,
                            urgentID: urgentID,
                            compactSingle: false,
                            isHistory: false,
                            hidesListName: !omitHeader
                        )
                        HoloHairlineDivider()
                    }
                }
            }

            if !completedToday.isEmpty {
                completedTodayFold(completedToday)
            }
        }
    }

    // MARK: - 历史范围（已完成 / 归档）

    @ViewBuilder
    private var historicalSection: some View {
        let members = model.historicalMembers
        if members.isEmpty {
            emptyQuietState
        } else {
            if let segments = TaskPaperListLogic.hero(
                kind: .history,
                remaining: members.count,
                overdue: 0,
                completedToday: 0
            ) {
                verdictView(segments)
            }
            HoloHairlineDivider()
                .padding(.top, 16)
            VStack(spacing: 0) {
                ForEach(members) { member in
                    paperRow(
                        member,
                        context: .history,
                        urgentID: nil,
                        compactSingle: false,
                        isHistory: true
                    )
                    HoloHairlineDivider()
                }
            }
        }
    }

    // MARK: - 全部完成收尾态（原型 A·4）

    private func allDoneClosingView(completedToday: [TaskRecordSnapshot]) -> some View {
        let tomorrow = model.tomorrowPreviewMembers
        return VStack(alignment: .leading, spacing: 0) {
            Text(String(localized: "今天的事，\n都放下了。"))
                .font(.holoEditorialSerifFixed(size: 22))
                .lineSpacing(10)
                .foregroundStyle(Color.holoInkDeep)
                .padding(.top, 64)

            if !tomorrow.isEmpty {
                Text(String(localized: "明天"))
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(1.8)
                    .foregroundStyle(Color.holoInkSoft)
                    .padding(.top, 46)
                    .padding(.bottom, 6)

                VStack(spacing: 0) {
                    ForEach(tomorrow) { member in
                        TaskPaperRow(
                            member: member,
                            context: .tomorrowPreview,
                            calendar: model.calendar,
                            now: model.now,
                            isUrgent: false,
                            isCompleting: false,
                            isCompleted: false,
                            isHistoryRow: false,
                            isReadOnlyPreview: true,
                            compactSingle: false,
                            isInTodayPlan: false,
                            actions: actions
                        )
                        if member.id != tomorrow.last?.id {
                            HoloHairlineDivider()
                        }
                    }
                }
            }

            completedTodayFold(completedToday)
        }
    }

    // MARK: - 已完成折叠组

    private func completedTodayFold(_ members: [TaskRecordSnapshot]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : HoloAnimation.standard) {
                    completedExpanded.toggle()
                }
                HapticManager.selection()
            } label: {
                HStack(spacing: 6) {
                    Text(String(localized: "已完成 · \(members.count)"))
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(1.6)
                        .monospacedDigit()
                        .foregroundStyle(Color.holoInkSoft)
                    Image(systemName: completedExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.holoInkFaint)
                    Spacer()
                }
                .padding(.top, 24)
                .padding(.bottom, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if completedExpanded {
                VStack(spacing: 0) {
                    ForEach(members) { member in
                        TaskPaperRow(
                            member: member,
                            context: .history,
                            calendar: model.calendar,
                            now: model.now,
                            isUrgent: false,
                            isCompleting: false,
                            isCompleted: true,
                            isHistoryRow: true,
                            isReadOnlyPreview: false,
                            compactSingle: false,
                            isInTodayPlan: false,
                            actions: actions
                        )
                        HoloHairlineDivider()
                    }
                }
                .transition(.opacity)
            }
        }
    }

    // MARK: - 子组件

    private func verdictView(_ segments: [TaskPaperHeroSegment]) -> some View {
        let mapped: [HoloVerdictSegment] = segments.map { seg in
            switch seg {
            case .plain(let text): return HoloVerdictSegment(text: text, style: .plain)
            case .emphasis(let text): return HoloVerdictSegment(text: text, style: .emphasis)
            }
        }
        return HoloVerdictLine(segments: mapped, size: 15.5)
            .padding(.top, 6)
            .padding(.bottom, 2)
    }

    private func bucketHeader(_ title: String, strongRule: Bool, dotColor: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .tracking(1.2)
                    .monospacedDigit()
                    .foregroundStyle(dotColor != nil ? Color.holoToolText : Color.holoInkSoft)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if strongRule {
                Rectangle()
                    .fill(Color.holoRuleStrong)
                    .frame(height: 0.5)
                    .accessibilityHidden(true)
            }
        }
        .padding(.top, 20)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func paperRow(
        _ member: TaskRecordSnapshot,
        context: TaskPaperRowContext,
        urgentID: UUID?,
        compactSingle: Bool,
        isHistory: Bool,
        hidesListName: Bool = false
    ) -> some View {
        let isCompleting = model.isCompletionInFlight(member.id)
        let swipeEnabled = !isHistory && !isCompleting && !member.completed

        return TaskPaperSwipeRow(
            rowID: member.id,
            enabled: swipeEnabled,
            activeSwipeID: $activeSwipeID,
            onTomorrow: { postponeToTomorrow(member) },
            onReschedule: { actions.onChangeDue(member) },
            onDelete: { actions.onDelete(member) },
            onVoiceAction: actions.onVoiceAction.map { handler in { handler(member) } }
        ) {
            TaskPaperRow(
                member: member,
                context: context,
                calendar: model.calendar,
                now: model.now,
                isUrgent: urgentID == member.id,
                isCompleting: isCompleting,
                isCompleted: member.completed,
                isHistoryRow: isHistory,
                isReadOnlyPreview: false,
                compactSingle: compactSingle,
                isInTodayPlan: model.todayEntryIDs.contains(member.id),
                hidesListNameInMeta: hidesListName,
                actions: actions
            )
        }
        .id("task-\(member.id.uuidString)")
    }

    private var emptyQuietState: some View {
        HoloQuietEmptyState(
            line: emptyPoeticLine,
            byline: "想做点什么，就写下来",
            actionTitle: "写第一件事",
            actionStyle: .ink,
            action: onCreateTask,
            actionIdentifier: "taskEmptyCtaV2"
        )
        .padding(.top, 24)
    }

    private var emptyPoeticLine: LocalizedStringKey {
        switch model.scope {
        case .todayDue: return "今天还是\n一张白纸。"
        case .overdue: return "没有过期的事。"
        case .inbox: return "收件箱空着。"
        case .completed: return "还没有完成的记录。"
        case .archived: return "还没有归档的任务。"
        default: return "手头还是\n一张白纸。"
        }
    }

    private var loadingSkeleton: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(0..<3, id: \.self) { _ in
                HStack(alignment: .top, spacing: 14) {
                    HoloSkeletonBlock(width: 22, height: 22)
                    VStack(alignment: .leading, spacing: 6) {
                        HoloSkeletonBlock(width: 200, height: 14)
                        HoloSkeletonBlock(width: 90, height: 10)
                    }
                }
            }
        }
        .padding(.top, 20)
    }

    // MARK: - 左滑「明天」快捷改期与 3 秒撤回

    private func postponeToTomorrow(_ member: TaskRecordSnapshot) {
        guard let task = repository.findTask(by: member.id) else { return }
        if task.repeatRule != nil {
            HoloToastCenter.shared.show(String(localized: "重复任务请在详情里改期"), type: .info)
            return
        }
        if TaskQuickPostpone.isAlreadyTomorrow(dueDate: member.dueDate, now: model.now, calendar: model.calendar) {
            HoloToastCenter.shared.show(String(localized: "已经是明天了"), type: .info)
            return
        }

        let target = TaskQuickPostpone.tomorrow(
            dueDate: member.dueDate,
            isAllDay: member.isAllDay,
            now: model.now,
            calendar: model.calendar
        )
        let undoRecord = QuickPostponeUndo(
            taskID: member.id,
            oldDueDate: member.dueDate,
            oldIsAllDay: member.isAllDay
        )

        do {
            try repository.updateTask(
                task,
                dueDate: .set(target.dueDate),
                isAllDay: target.isAllDay
            )
            HapticManager.light()
            model.reload()
            withAnimation(reduceMotion ? nil : HoloAnimation.standard) {
                quickPostponeUndo = undoRecord
            }
            let recordID = undoRecord.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                if quickPostponeUndo?.id == recordID {
                    withAnimation(reduceMotion ? nil : HoloAnimation.standard) {
                        quickPostponeUndo = nil
                    }
                }
            }
        } catch {
            HoloToastCenter.shared.show(String(localized: "改期失败，请重试"), type: .error)
        }
    }

    private func quickPostponeBanner(_ undo: QuickPostponeUndo) -> some View {
        HStack(spacing: 14) {
            Text(String(localized: "已改到明天"))
                .font(.system(size: 13.5))
                .foregroundStyle(Color.holoToolBackground)
            Button {
                if let task = repository.findTask(by: undo.taskID) {
                    try? repository.updateTask(
                        task,
                        dueDate: undo.oldDueDate.map { .set($0) } ?? .clear,
                        isAllDay: undo.oldIsAllDay
                    )
                    model.reload()
                    HapticManager.light()
                }
                withAnimation(reduceMotion ? nil : HoloAnimation.quick) {
                    quickPostponeUndo = nil
                }
            } label: {
                Text(String(localized: "撤销"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Color.holoToolAction)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18)
        .background(Capsule().fill(Color.holoInkDeep))
    }
}
