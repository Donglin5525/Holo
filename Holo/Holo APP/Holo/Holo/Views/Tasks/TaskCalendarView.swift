//
//  TaskCalendarView.swift
//  Holo
//
//  任务日历容器（2026-12-19 减负与日/周/月三视图改造）：
//  - 统一使用日历独立清单筛选口径（不受四象限/列表「今天」「逾期」限制）；
//  - Paper 开启时：
//    - 日：极薄 7 天纸感周条 + 按需「全天」折叠条 + 减负版单日时间轴（点空白小时弹排程抽屉）
//    - 周：周 A · 7 列时间块网格（点日期头直达单日，点列弹当天抽屉）
//    - 月：方案 A · 全景大月历（格内直接展示任务条，点日期弹当天抽屉）
//  - Paper 关闭时保留旧版回退路径。
//

import SwiftUI

struct TaskCalendarView: View {

    @ObservedObject var model: TaskExperienceViewModel
    @ObservedObject var session: TaskPresentationSession
    let repository: TodoRepository
    let actions: TaskRowActionHandlers
    let onOpenDetail: (UUID) -> Void
    let onCreateForSelectedDay: () -> Void
    let onCreateAtHour: (Int) -> Void
    var scrollProxy: ScrollViewProxy? = nil

    @State private var showUnplannedSheet = false
    @State private var showOverdueSheet = false
    @State private var isAllDayExpanded = false
    @State private var selectedSheetDay: Date? = nil
    /// 某一期后续期的只读详情（单日时间轴「全天」条点开；月 / 周视图走当天抽屉的内嵌详情）
    @State private var occurrenceDetail: RepeatOccurrence?
    @State private var hourSlotSelection: HourSlotSelection? = nil
    @State private var slotScheduleTarget: SlotScheduleTarget? = nil
    @State private var timelineScrollProxy: ScrollViewProxy? = nil
    @ObservedObject private var completionCoordinator = HoloTaskCompletionCoordinator.shared

    private struct DaySheetItem: Identifiable {
        let day: Date
        var id: TimeInterval { day.timeIntervalSince1970 }
    }

    private struct HourSlotSelection: Identifiable {
        let hour: Int
        var id: Int { hour }
    }

    private struct SlotScheduleTarget: Identifiable {
        let id = UUID()
        let snapshot: TaskRecordSnapshot
        let preferredStart: Date
    }

    private var calendar: Calendar { model.calendar }

    private var members: [TaskRecordSnapshot] {
        model.calendarMembers(
            showsCompleted: session.calendarShowsCompleted,
            listFilter: session.calendarListFilter
        )
    }

    private var unplannedMembersList: [TaskRecordSnapshot] {
        let active = members.filter { !$0.completed }
        return TaskCalendarProjection.unplannedMembers(from: active, now: model.now, calendar: calendar)
    }

    /// 重复任务按规则推算出的后续期（今天起往后 8 周；清单筛选与真实成员同口径）。
    /// 不是真实记录：三个视图里只读展示，不进 members，勾选 / 安排 / 待安排这些动作都碰不到它
    private var projected: [RepeatOccurrence] {
        model.calendarProjectedOccurrences(listFilter: session.calendarListFilter)
    }

    private var projectedByDay: [Date: [RepeatOccurrence]] {
        RepeatOccurrenceProjector.occurrencesByDay(projected, calendar: calendar)
    }

    /// 关掉当前弹层后再打开真实任务详情（同一挂载点同一时刻只能有一个弹层）
    private func openTaskDetailAfterSheetCloses(_ taskID: UUID) {
        selectedSheetDay = nil
        occurrenceDetail = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            onOpenDetail(taskID)
        }
    }

    var body: some View {
        Group {
            if TaskPaperFlag.isEnabled {
                paperBody
            } else {
                legacyBody
            }
        }
        .sheet(item: Binding(
            get: { selectedSheetDay.map { DaySheetItem(day: $0) } },
            set: { selectedSheetDay = $0?.day }
        )) { item in
            let proj = TaskCalendarProjection.dayProjection(
                day: item.day,
                members: members,
                now: model.now,
                calendar: calendar
            )
            TaskPaperCalendarDaySheet(
                day: item.day,
                isToday: calendar.isDate(item.day, inSameDayAs: model.now),
                members: proj.members,
                projectedOccurrences: projectedByDay[calendar.startOfDay(for: item.day)] ?? [],
                isCompleting: { model.isCompletionInFlight($0) },
                calendar: calendar,
                sourceTask: { taskID in model.snapshots.first { $0.id == taskID } },
                onToggleCompletion: { actions.onToggleCompletion($0) },
                onOpenDetail: { member in
                    selectedSheetDay = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        onOpenDetail(member.id)
                    }
                },
                onJumpToTask: { occurrence in
                    openTaskDetailAfterSheetCloses(occurrence.taskID)
                },
                onEnterDayTimeline: {
                    let targetDay = item.day
                    selectedSheetDay = nil
                    session.selectDay(targetDay)
                    withAnimation(HoloAnimation.quick) {
                        session.calendarMode = .day
                    }
                },
                onCreateForDay: {
                    session.selectDay(item.day)
                    selectedSheetDay = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        onCreateForSelectedDay()
                    }
                },
                onClose: { selectedSheetDay = nil }
            )
        }
        .sheet(item: $occurrenceDetail) { occurrence in
            let source = model.snapshots.first { $0.id == occurrence.taskID }
            TaskRepeatOccurrenceDetailSheet(
                occurrence: occurrence,
                sourceTask: source,
                onClose: { occurrenceDetail = nil },
                onJumpToTask: source == nil ? nil : { openTaskDetailAfterSheetCloses(occurrence.taskID) }
            )
        }
        .sheet(item: $hourSlotSelection) { slot in
            TaskPaperHourSlotSheet(
                day: session.selectedDay,
                hour: slot.hour,
                unplannedMembers: unplannedMembersList,
                calendar: calendar,
                onCreateAtHour: {
                    let hour = slot.hour
                    hourSlotSelection = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        onCreateAtHour(hour)
                    }
                },
                onPlaceTask: { member in
                    let start = TaskPlannedTimeDefaults.hourSlot(
                        day: session.selectedDay,
                        hour: slot.hour,
                        calendar: calendar
                    ).start
                    hourSlotSelection = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        slotScheduleTarget = SlotScheduleTarget(snapshot: member, preferredStart: start)
                    }
                },
                onClose: { hourSlotSelection = nil }
            )
        }
        .sheet(item: $slotScheduleTarget) { target in
            TaskPlannedRangeQuickSheet(
                repository: repository,
                snapshot: target.snapshot,
                defaultDay: session.selectedDay,
                preferredStart: target.preferredStart,
                onApplied: { plannedDay in
                    if let plannedDay {
                        session.revealDay(plannedDay)
                    }
                    model.reload()
                }
            )
        }
        .sheet(isPresented: $showUnplannedSheet) {
            TaskPresentationListSheet(
                title: String(localized: "待安排 · \(monthDayText(session.selectedDay))"),
                members: unplannedMembersList,
                model: model,
                actions: actions,
                onUndoCompletion: {
                    completionCoordinator.undo(in: repository)
                    HapticManager.light()
                },
                footnote: String(localized: "没有计划时段的任务，包括已设截止的任务。选择任务后可安排到当前选中日。")
            )
        }
        .sheet(isPresented: $showOverdueSheet) {
            TaskPresentationListSheet(
                title: String(localized: "逾期任务"),
                members: TaskCalendarProjection.overdueMembers(from: model.activeMembers, asOf: model.now, calendar: calendar),
                model: model,
                actions: actions,
                onUndoCompletion: {
                    completionCoordinator.undo(in: repository)
                    HapticManager.light()
                },
                footnote: String(localized: "当前范围内已过截止时间的任务，与选中日期无关。")
            )
        }
        .onChange(of: session.calendarMode) { _, newMode in
            guard newMode == .day else { return }
            scrollToDayStart()
        }
        .onChange(of: session.selectedDay) { _, _ in
            isAllDayExpanded = false
            guard session.calendarMode == .day else { return }
            scrollToDayStart()
        }
        #if DEBUG
        // 走查数据播种：仅 DEBUG + 启动参数 UITEST_SEED_CALENDAR_REPEAT，生产包里没有这段
        .task { await TaskCalendarRepeatUITestSeeder.seedIfNeeded(repository: repository) }
        #endif
    }

    // MARK: - 纸感日 / 周 / 月主体

    private var paperBody: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            macCalendarBar
            #endif

            switch session.calendarMode {
            case .day:
                paperDayContent
            case .week:
                TaskPaperCalendarWeekView(
                    selectedDay: session.selectedDay,
                    today: model.now,
                    members: members,
                    projectedOccurrences: projected,
                    now: model.now,
                    calendar: calendar,
                    onTapDayColumn: { day in
                        session.selectDay(day)
                        selectedSheetDay = day
                    },
                    onJumpToDay: { day in
                        session.selectDay(day)
                        withAnimation(HoloAnimation.quick) {
                            session.calendarMode = .day
                        }
                    },
                    onShiftWeek: { session.shiftWeek(direction: $0) }
                )
            case .month:
                TaskPaperCalendarMonthView(
                    monthAnchor: session.displayedMonth,
                    selectedDay: session.selectedDay,
                    today: model.now,
                    members: members,
                    projectedOccurrences: projected,
                    now: model.now,
                    calendar: calendar,
                    onSelectDay: { day in
                        session.selectDay(day)
                        selectedSheetDay = day
                    },
                    onShiftMonth: { session.shiftMonth(direction: $0) }
                )
            }
        }
    }

    #if os(macOS)
    /// macOS 专用紧凑日历头（主刊头在 Mac 上已收进统一顶栏）
    private var macCalendarBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                Button {
                    stepPeriod(-1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.holoInkSoft)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Text(macPeriodTitle)
                    .font(.holoEditorialSerifFixed(size: 17, bold: true))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoInkDeep)

                Button {
                    stepPeriod(1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.holoInkSoft)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if session.needsBackToToday {
                Button {
                    session.goToday()
                } label: {
                    Text(String(localized: "回今天"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.holoToolAction)
                }
                .buttonStyle(.plain)
            }

            Spacer()

            HStack(spacing: 14) {
                ForEach(TaskCalendarMode.allCases) { mode in
                    let isSelected = session.calendarMode == mode
                    Button {
                        withAnimation(HoloAnimation.quick) {
                            session.calendarMode = mode
                        }
                    } label: {
                        Text(mode.displayTitle)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Color.holoInkDeep : Color.holoInkSoft)
                            .padding(.bottom, 3)
                            .overlay(alignment: .bottom) {
                                if isSelected {
                                    Rectangle()
                                        .fill(Color.holoInkDeep)
                                        .frame(height: 1.5)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, HoloSpacing.page)
        .padding(.vertical, 8)
        .background(Color.holoToolBackground)
    }

    private var macPeriodTitle: String {
        let day = session.selectedDay
        let year = calendar.component(.year, from: day)
        let month = calendar.component(.month, from: day)
        let dateNum = calendar.component(.day, from: day)
        switch session.calendarMode {
        case .day:
            return session.isTodaySelected
                ? String(localized: "今天 · \(month)月\(dateNum)日")
                : String(format: "%d月%d日", month, dateNum)
        case .week:
            let weekNum = Calendar(identifier: .iso8601).component(.weekOfYear, from: day)
            return session.isCurrentWeekSelected
                ? String(localized: "本周")
                : String(localized: "第 \(weekNum) 周")
        case .month:
            return String(format: "%d 年 %d 月", year, month)
        }
    }

    private func stepPeriod(_ direction: Int) {
        switch session.calendarMode {
        case .day: session.shiftDay(direction: direction)
        case .week: session.shiftWeek(direction: direction)
        case .month: session.shiftMonth(direction: direction)
        }
    }
    #endif

    // MARK: - 纸感单日视图（极薄周条 + 按需「全天」条 + 极简时间轴）

    private var paperDayContent: some View {
        let projection = dayProjection
        let weekDays = TaskCalendarGridModel.weekDays(around: session.selectedDay, calendar: calendar)
        let counts = TaskCalendarProjection.dayCounts(days: weekDays, members: members, calendar: calendar)
        // 周条上的圆点：这一天有真实任务、或有重复任务的后续期，都点亮
        let stripCounts = counts.merging(projectedByDay.mapValues(\.count)) { $0 + $1 }
        let upcoming = projectedByDay[calendar.startOfDay(for: session.selectedDay)] ?? []

        return VStack(spacing: 0) {
            Rectangle()
                .fill(Color.holoRule)
                .frame(height: 0.5)

            paperSlimWeekStrip(days: weekDays, dayCounts: stripCounts)
                .padding(.horizontal, 12)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 50)
                        .onEnded { value in
                            let dx = value.translation.width
                            let dy = value.translation.height
                            guard abs(dx) > 56, abs(dx) > abs(dy) * 2 else { return }
                            HapticManager.selection()
                            session.shiftWeek(direction: dx < 0 ? 1 : -1)
                        }
                )

            Rectangle()
                .fill(Color.holoRule)
                .frame(height: 0.5)

            if !projection.dueOnlyMembers.isEmpty || !upcoming.isEmpty {
                allDayFoldSection(dues: projection.dueOnlyMembers, upcoming: upcoming)
            }

            ScrollView {
                ScrollViewReader { proxy in
                    TaskPaperDayTimelineView(
                        projection: projection,
                        model: model,
                        session: session,
                        calendar: calendar,
                        actions: actions,
                        repository: repository,
                        onOpenDetail: onOpenDetail,
                        onTapEmptyHour: { hour in
                            hourSlotSelection = HourSlotSelection(hour: hour)
                        },
                        hasUpcomingOccurrences: !upcoming.isEmpty
                    )
                    .padding(.horizontal, HoloSpacing.page)
                    .padding(.top, 10)
                    .padding(.bottom, 140)
                    .onAppear {
                        timelineScrollProxy = proxy
                        scrollToDayStart(using: proxy)
                    }
                }
            }
        }
    }

    private func paperSlimWeekStrip(days: [Date], dayCounts: [Date: Int]) -> some View {
        let weekdayNames = [
            String(localized: "一"),
            String(localized: "二"),
            String(localized: "三"),
            String(localized: "四"),
            String(localized: "五"),
            String(localized: "六"),
            String(localized: "日")
        ]

        return HStack(spacing: 0) {
            ForEach(Array(days.enumerated()), id: \.element) { index, day in
                let isToday = calendar.isDate(day, inSameDayAs: model.now)
                let isSelected = calendar.isDate(day, inSameDayAs: session.selectedDay)
                let hasAny = (dayCounts[calendar.startOfDay(for: day)] ?? 0) > 0

                Button {
                    HapticManager.selection()
                    session.selectDay(day)
                } label: {
                    VStack(spacing: 2) {
                        Text(weekdayNames[index])
                            .font(.system(size: 10))
                            .foregroundStyle(Color.holoInkSoft)

                        Text(verbatim: "\(calendar.component(.day, from: day))")
                            .font(.system(size: 13.5, weight: (isSelected || isToday) ? .semibold : .regular))
                            .monospacedDigit()
                            .foregroundStyle(isSelected ? (isToday ? Color.white : Color.holoToolBackground) : (isToday ? Color.holoToolAction : Color.holoInkDeep))
                            .frame(width: 26, height: 26)
                            .background(
                                Circle().fill(isSelected ? (isToday ? Color.holoToolAction : Color.holoInkDeep) : Color.clear)
                            )
                            .overlay(
                                Circle().strokeBorder(isToday && !isSelected ? Color.holoToolAction : Color.clear, lineWidth: 1)
                            )

                        Circle()
                            .fill(hasAny ? Color.holoInkSoft : Color.clear)
                            .frame(width: 4, height: 4)
                    }
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(format: "%d月%d日", calendar.component(.month, from: day), calendar.component(.day, from: day)))
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        }
        .padding(.vertical, 3)
    }

    /// 「全天」折叠条：当日截止但当天没有时间块的任务；重复任务的后续期排在它们之后，只读
    private func allDayFoldSection(dues: [TaskRecordSnapshot], upcoming: [RepeatOccurrence]) -> some View {
        let totalCount = dues.count + upcoming.count
        let firstTitle = dues.first?.title ?? upcoming.first?.title ?? ""
        let previewText = totalCount == 1
            ? firstTitle
            : String(localized: "\(firstTitle) 等 \(totalCount) 项")

        return VStack(spacing: 0) {
            Button {
                withAnimation(HoloAnimation.quick) {
                    isAllDayExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Text(String(localized: "全天"))
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(Color.holoInkDeep)
                    Text(previewText)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.holoInkSoft)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.holoInkSoft)
                        .rotationEffect(.degrees(isAllDayExpanded ? 180 : 0))
                }
                .padding(.horizontal, HoloSpacing.page)
                .frame(minHeight: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isAllDayExpanded {
                VStack(spacing: 0) {
                    ForEach(dues) { member in
                        let isDone = member.completed || model.isCompletionInFlight(member.id)
                        HStack(spacing: 8) {
                            TaskPaperCheckCircle(
                                state: isDone ? .done : .open,
                                size: 16,
                                accessibilityLabelText: isDone
                                    ? String(localized: "恢复 \(member.title)")
                                    : String(localized: "完成 \(member.title)"),
                                action: {
                                    HapticManager.light()
                                    actions.onToggleCompletion(member)
                                }
                            )
                            .padding(.leading, -12)

                            Button {
                                onOpenDetail(member.id)
                            } label: {
                                HStack {
                                    Text(member.title)
                                        .font(.system(size: 13.5))
                                        .foregroundStyle(isDone ? Color.holoInkSoft : Color.holoInkDeep)
                                        .strikethrough(isDone, color: Color.holoInkSoft)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(dueLabel(member))
                                        .font(.system(size: 11))
                                        .monospacedDigit()
                                        .foregroundStyle(Color.holoInkSoft)
                                }
                                .frame(minHeight: 36)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        if member.id != dues.last?.id {
                            HoloHairlineDivider()
                        }
                    }

                    if !dues.isEmpty, !upcoming.isEmpty {
                        HoloHairlineDivider()
                    }

                    ForEach(upcoming) { occurrence in
                        upcomingFoldRow(occurrence)
                        if occurrence.id != upcoming.last?.id {
                            HoloHairlineDivider()
                        }
                    }
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.bottom, 6)
            }

            Rectangle()
                .fill(Color.holoRule)
                .frame(height: 0.5)
        }
        .background(Color.holoPaperWarm)
    }

    /// 折叠条里的重复任务后续期：占着勾选圈的位置让标题左缘对齐；只读，点开看只读详情
    private func upcomingFoldRow(_ occurrence: RepeatOccurrence) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "repeat")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Color.holoToolTextSecondary)
                .frame(width: 16, height: 16)
                .padding(.leading, -12)
                .accessibilityHidden(true)

            Button {
                occurrenceDetail = occurrence
            } label: {
                HStack {
                    Text(occurrence.title)
                        .font(.system(size: 13.5))
                        .foregroundStyle(Color.holoInkDeep)
                        .lineLimit(1)
                    Spacer()
                    Text(RepeatOccurrenceText.timeText(occurrence))
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoInkSoft)
                }
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "\(occurrence.repeatLabel)，\(occurrence.title)"))
        }
    }

    private func dueLabel(_ member: TaskRecordSnapshot) -> String {
        if member.isAllDay { return String(localized: "全天") }
        guard let due = member.dueDate else { return String(localized: "全天") }
        return String(localized: "\(Self.dueTimeFormatter.string(from: due))截止")
    }

    private static let dueTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    // MARK: - 旧版回退路径（TaskPaperFlag 关闭时保留）

    private var legacyBody: some View {
        ScrollView {
            VStack(spacing: 0) {
                if session.calendarMode == .month {
                    TaskCalendarMonthGrid(
                        monthAnchor: session.displayedMonth,
                        selectedDay: session.selectedDay,
                        today: model.now,
                        calendar: calendar,
                        dayCounts: TaskCalendarProjection.dayCounts(
                            days: TaskCalendarGridModel.monthGridDays(anchor: session.displayedMonth, calendar: calendar),
                            members: members,
                            calendar: calendar
                        ),
                        onSelectDay: { session.selectDay($0) }
                    )
                    TaskDayAgendaView(
                        projection: dayProjection,
                        model: model,
                        session: session,
                        calendar: calendar,
                        actions: actions,
                        onCreateForSelectedDay: onCreateForSelectedDay,
                        onOpenUnplanned: { showUnplannedSheet = true }
                    )
                } else {
                    TaskDayTimelineView(
                        projection: dayProjection,
                        model: model,
                        session: session,
                        calendar: calendar,
                        actions: actions,
                        repository: repository,
                        onOpenDetail: onOpenDetail,
                        onCreateAtHour: onCreateAtHour
                    )
                }
                Color.clear.frame(height: 140)
            }
            .padding(.horizontal, HoloSpacing.page)
            .padding(.top, HoloSpacing.xs)
        }
    }

    // MARK: - 投影与首滚

    private var dayProjection: TaskCalendarProjection.DayProjection {
        TaskCalendarProjection.dayProjection(
            day: session.selectedDay,
            members: members,
            now: model.now,
            calendar: calendar
        )
    }

    private func scrollToDayStart(using explicitProxy: ScrollViewProxy? = nil) {
        guard let proxy = explicitProxy ?? timelineScrollProxy ?? scrollProxy else { return }
        let planned = dayProjection.plannedMembers
        let targetHour: Int
        if let earliest = planned.compactMap(\.plannedStart).min() {
            targetHour = max(0, calendar.component(.hour, from: earliest) - 1)
        } else {
            targetHour = 8
        }
        DispatchQueue.main.async {
            withAnimation {
                proxy.scrollTo("hour-\(targetHour)", anchor: .top)
            }
        }
    }

    private func monthDayText(_ day: Date) -> String {
        let components = calendar.dateComponents([.month, .day], from: day)
        return String(format: "%d月%d日", components.month ?? 0, components.day ?? 0)
    }
}
