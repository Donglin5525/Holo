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

    private var overdueIDsSignature: [UUID] {
        guard !model.scope.isHistorical && model.scope != .overdue else { return [] }
        return model.paperOverduePartition.overdueDisplayMembers.map(\.id)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                ScrollViewReader { proxy in
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if model.isLoading {
                            loadingSkeleton
                        } else if model.loadFailed && model.snapshots.isEmpty {
                            loadFailedState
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
                    .onAppear {
                        onScrollProxyReady(proxy)
                        syncOverdueFoldState()
                    }
                    .onChange(of: overdueIDsSignature) { _, _ in
                        syncOverdueFoldState()
                    }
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
                syncOverdueFoldState()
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

    private func syncOverdueFoldState() {
        guard !model.scope.isHistorical && model.scope != .overdue else { return }
        let ids = Set(model.paperOverduePartition.overdueDisplayMembers.map(\.id))
        model.syncOverdueFold(scope: model.scope, overdueIDs: ids)
    }

    // MARK: - 今天范围（过期折叠组 + 时间段分组 + 稀疏态 + 收尾态 + 今日已完成折叠组）

    @ViewBuilder
    private var todaySection: some View {
        let partition = model.paperOverduePartition
        let completedToday = model.completedTodayMembers

        if partition.deduplicatedDisplayMembers.isEmpty {
            if !completedToday.isEmpty {
                allDoneClosingView(completedToday: completedToday)
            } else if !model.hasAnyNonDeletedTask {
                firstTimeEmptyState
            } else {
                scopedEmptyState
            }
        } else {
            if !partition.overdueDisplayMembers.isEmpty {
                overdueFoldSection(
                    members: partition.overdueDisplayMembers,
                    activeCount: partition.overdueActiveCount,
                    context: .todayGroup,
                    hidesListName: false
                )
            }

            if !partition.regularDisplayMembers.isEmpty {
                if partition.overdueDisplayMembers.isEmpty,
                   partition.regularDisplayMembers.count == 1,
                   let only = partition.regularDisplayMembers.first {
                    // 仅 1 条非过期任务且无过期时省去组头
                    HoloHairlineDivider()
                        .overlay(Color.holoRuleStrong.frame(height: 0.5))
                        .padding(.top, 16)
                    paperRow(
                        only,
                        context: .todayGroup,
                        compactSingle: true,
                        isHistory: false
                    )
                    HoloHairlineDivider()
                } else {
                    let buckets = TaskPaperListLogic.groups(
                        partition.regularDisplayMembers,
                        now: model.now,
                        calendar: model.calendar
                    )
                    ForEach(buckets, id: \.bucket.id) { item in
                        let bucketActiveCount = item.members.filter { !model.isCompletionInFlight($0.id) }.count
                        bucketHeader(
                            bucketActiveCount > 0 ? "\(item.bucket.title)  \(bucketActiveCount)" : item.bucket.title,
                            strongRule: true
                        )
                        VStack(spacing: 0) {
                            ForEach(item.members) { member in
                                paperRow(
                                    member,
                                    context: .todayGroup,
                                    compactSingle: false,
                                    isHistory: false
                                )
                                HoloHairlineDivider()
                            }
                        }
                        .animation(reduceMotion ? nil : HoloAnimation.smooth, value: item.members.map(\.id))
                    }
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
        let partition = model.paperOverduePartition
        let completedToday = model.completedTodayMembers

        if partition.deduplicatedDisplayMembers.isEmpty {
            if !model.hasAnyNonDeletedTask && model.scope != .overdue {
                firstTimeEmptyState
            } else if model.scope == .allUncompleted {
                allClearedState(completedToday: completedToday)
            } else {
                scopedEmptyState
            }
        } else if model.scope == .overdue {
            // 「已过期」专页：直接列出，不叠加同名「已过期」分组或折叠
            HoloHairlineDivider()
                .padding(.top, 12)
            VStack(spacing: 0) {
                ForEach(partition.overdueDisplayMembers) { member in
                    paperRow(
                        member,
                        context: .general,
                        compactSingle: false,
                        isHistory: false,
                        hidesListName: false
                    )
                    HoloHairlineDivider()
                }
            }
        } else {
            let hasOverdue = !partition.overdueDisplayMembers.isEmpty
            let isSingleListScope: Bool = {
                if case .list = model.scope { return true }
                return false
            }()

            if hasOverdue {
                overdueFoldSection(
                    members: partition.overdueDisplayMembers,
                    activeCount: partition.overdueActiveCount,
                    context: .general,
                    hidesListName: isSingleListScope
                )
            }

            let sections = TaskPaperListLogic.regularListSections(
                scope: model.scope,
                regularMembers: partition.regularDisplayMembers,
                completingIDs: model.activeCompletingIDs,
                activeLists: model.activeListDescriptors,
                hasOverdueSection: hasOverdue,
                now: model.now,
                calendar: model.calendar
            )

            ForEach(sections) { section in
                if section.showsHeader {
                    bucketHeader(
                        section.activeCount > 0 ? "\(section.title)  \(section.activeCount)" : section.title,
                        strongRule: true,
                        dotColor: TaskPaperListColor.resolve(listID: section.listID, colorHex: section.colorHex)
                    )
                } else if !hasOverdue {
                    HoloHairlineDivider()
                        .padding(.top, 12)
                }

                VStack(spacing: 0) {
                    ForEach(section.members) { member in
                        paperRow(
                            member,
                            context: .general,
                            compactSingle: false,
                            isHistory: false,
                            hidesListName: section.hidesRowListName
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

    // MARK: - 可折叠「已过期 N」分组（原型 01 / 02 屏）

    @ViewBuilder
    private func overdueFoldSection(
        members: [TaskRecordSnapshot],
        activeCount: Int,
        context: TaskPaperRowContext,
        hidesListName: Bool
    ) -> some View {
        let isCollapsed = model.isOverdueCollapsed(for: model.scope)
        let stateLabel = isCollapsed ? String(localized: "展开") : String(localized: "收起")
        let countLabel = activeCount > 0 ? "\(activeCount)" : ""

        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : HoloAnimation.standard) {
                    model.toggleOverdueFold(for: model.scope)
                }
                HapticManager.selection()
            } label: {
                HStack(spacing: 6) {
                    Text(String(localized: "已过期"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color.holoChart4)
                    if !countLabel.isEmpty {
                        Text(countLabel)
                            .font(.system(size: 13.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoChart4)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 3) {
                        Text(stateLabel)
                            .font(.system(size: 12.5, weight: .medium))
                        Image(systemName: isCollapsed ? "chevron.down" : "chevron.up")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(Color.holoChart4)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(String(localized: "已过期，\(activeCount) 件，\(isCollapsed ? "已折叠" : "已展开")"))
            .accessibilityHint(String(localized: "轻点切换展开或收起"))
            .accessibilityIdentifier("task.overdue.foldHeader")

            Rectangle()
                .fill(Color.holoChart4.opacity(0.28))
                .frame(height: 0.5)
                .accessibilityHidden(true)

            if !isCollapsed {
                VStack(spacing: 0) {
                    ForEach(members) { member in
                        paperRow(
                            member,
                            context: context,
                            compactSingle: false,
                            isHistory: false,
                            hidesListName: hidesListName
                        )
                        HoloHairlineDivider()
                    }
                }
                .transition(.opacity)
            }
        }
        .padding(.top, 8)
    }

    // MARK: - 历史范围（已完成 / 归档）

    @ViewBuilder
    private var historicalSection: some View {
        let members = model.historicalMembers
        if members.isEmpty {
            scopedEmptyState
        } else {
            HoloHairlineDivider()
                .padding(.top, 12)
            VStack(spacing: 0) {
                ForEach(members) { member in
                    paperRow(
                        member,
                        context: .history,
                        compactSingle: false,
                        isHistory: true
                    )
                    HoloHairlineDivider()
                }
            }
        }
    }

    // MARK: - 全部完成收尾态（原型 40 屏）

    private func allDoneClosingView(completedToday: [TaskRecordSnapshot]) -> some View {
        let tomorrow = model.tomorrowPreviewMembers
        return VStack(alignment: .leading, spacing: 0) {
            Text(String(localized: "今天的事，\n都放下了。"))
                .font(.holoEditorialSerifFixed(size: 24))
                .lineSpacing(10)
                .foregroundStyle(Color.holoInkDeep)
                .padding(.top, 56)

            Text(String(localized: "其余的时间是你自己的。"))
                .font(.system(size: 13.5))
                .foregroundStyle(Color.holoInkSoft)
                .padding(.top, 10)

            if !tomorrow.isEmpty {
                Text(String(localized: "明天"))
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(1.2)
                    .foregroundStyle(Color.holoInkSoft)
                    .padding(.top, 42)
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

    // MARK: - 今日已完成折叠组

    private func completedTodayFold(_ members: [TaskRecordSnapshot]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : HoloAnimation.standard) {
                    completedExpanded.toggle()
                }
                HapticManager.selection()
            } label: {
                HStack(spacing: 6) {
                    Text(String(localized: "今日已完成 · \(members.count)"))
                        .font(.system(size: 12, weight: .semibold))
                        .tracking(1.2)
                        .monospacedDigit()
                        .foregroundStyle(Color.holoInkSoft)
                    Image(systemName: completedExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.holoInkFaint)
                    Spacer()
                }
                .frame(minHeight: 44)
                .padding(.top, 16)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "今日已完成，\(members.count) 件，\(completedExpanded ? "已展开" : "已折叠")"))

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
                    .font(.system(size: 13.5, weight: .semibold))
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
        .padding(.top, 18)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func paperRow(
        _ member: TaskRecordSnapshot,
        context: TaskPaperRowContext,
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
                isUrgent: false,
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

    /// 首次空库引导（仅全库无任何非删除任务记录时显示，原型 04 屏）
    private var firstTimeEmptyState: some View {
        HoloQuietEmptyState(
            line: "有什么事怕忘了？",
            byline: "比如「下班买牛奶」，写下来，做完就打个勾。",
            actionTitle: "添加第一件事",
            actionStyle: .ink,
            action: onCreateTask,
            actionIdentifier: "taskEmptyCtaV2"
        )
        .padding(.top, 36)
    }

    /// 全部未完成为空但历史上已有任务（非首用空库）
    private func allClearedState(completedToday: [TaskRecordSnapshot]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(String(localized: "手头的事，\n都放下了。"))
                .font(.holoEditorialSerifFixed(size: 24))
                .lineSpacing(10)
                .foregroundStyle(Color.holoInkDeep)
                .padding(.top, 56)

            Button(action: onCreateTask) {
                Text(String(localized: "记一件新事"))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.holoInkDeep)
                    .padding(.vertical, 8)
                    .overlay(alignment: .bottom) {
                        Rectangle()
                            .fill(Color.holoInkDeep)
                            .frame(height: 1)
                    }
            }
            .buttonStyle(.plain)
            .frame(minHeight: 44, alignment: .leading)

            if !completedToday.isEmpty {
                completedTodayFold(completedToday)
            }
        }
    }

    /// 当前范围为空（但其他范围可能有内容）
    private var scopedEmptyState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(emptyPoeticLine)
                .font(.holoEditorialSerifFixed(size: 22))
                .lineSpacing(8)
                .foregroundStyle(Color.holoInkDeep)
                .padding(.top, 56)

            if model.scope != .allUncompleted && !model.scope.isHistorical {
                HStack(spacing: 16) {
                    if model.scope != .overdue {
                        Button(action: onCreateTask) {
                            Text(String(localized: "记一件事"))
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(Color.holoInkDeep)
                                .padding(.vertical, 8)
                                .overlay(alignment: .bottom) {
                                    Rectangle()
                                        .fill(Color.holoInkDeep)
                                        .frame(height: 1)
                                }
                        }
                        .buttonStyle(.plain)
                        .frame(minHeight: 44)
                    }

                    Button {
                        HapticManager.selection()
                        model.scope = .allUncompleted
                    } label: {
                        Text(String(localized: "查看全部未完成"))
                            .font(.system(size: 14))
                            .foregroundStyle(Color.holoInkSoft)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                    .frame(minHeight: 44)
                }
            }
        }
    }

    private var loadFailedState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(String(localized: "任务暂时没能读出来"))
                .font(.holoEditorialSerifFixed(size: 20))
                .foregroundStyle(Color.holoInkDeep)
                .padding(.top, 56)
            Text(String(localized: "请稍后重试，不会影响已保存的记录。"))
                .font(.system(size: 13.5))
                .foregroundStyle(Color.holoInkSoft)
            Button {
                HapticManager.selection()
                model.reload()
            } label: {
                Text(String(localized: "重试"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.holoToolAction)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
        }
    }

    private var emptyPoeticLine: LocalizedStringKey {
        switch model.scope {
        case .todayDue: return "今天还没有安排。"
        case .overdue: return "没有过期的事。"
        case .inbox: return "收件箱空着。"
        case .completed: return "还没有完成的记录。"
        case .archived: return "还没有归档的任务。"
        default: return "这个清单还是空的。"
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
