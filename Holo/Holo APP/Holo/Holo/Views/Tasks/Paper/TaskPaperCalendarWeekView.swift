//
//  TaskPaperCalendarWeekView.swift
//  Holo
//
//  周 A · 7 列时间块网格：周一至周日并排铺开，按真实起止时刻落块，
//  顶部日期头点按直接跳进该日单日时间轴，点列内空白或色块弹出当天清单抽屉，
//  按需展示「全天」7 列细带，左右轻扫翻周。
//  重复任务按规则推算出的后续期只进「全天」细带（排在当日截止任务之后，不画成时间块），
//  点列弹出当天抽屉即可查看——它不是真实记录，时间轴上不给它可操作的位置。
//

import SwiftUI

struct TaskPaperCalendarWeekView: View {
    let selectedDay: Date
    let today: Date
    let members: [TaskRecordSnapshot]
    /// 重复任务的后续期（已按清单筛选；只读展示）
    let projectedOccurrences: [RepeatOccurrence]
    let now: Date
    let calendar: Calendar
    let onTapDayColumn: (Date) -> Void
    let onJumpToDay: (Date) -> Void
    let onShiftWeek: (Int) -> Void

    private let hourHeight: CGFloat = 42
    private let timeColumnWidth: CGFloat = 32
    private let horizontalInset: CGFloat = 10

    private var weekDays: [Date] {
        TaskCalendarGridModel.weekDays(around: selectedDay, calendar: calendar)
    }

    private var projections: [Date: TaskCalendarProjection.DayProjection] {
        TaskCalendarProjection.dayProjections(
            days: weekDays,
            members: members,
            now: now,
            calendar: calendar
        )
    }

    private var projectedByDay: [Date: [RepeatOccurrence]] {
        RepeatOccurrenceProjector.occurrencesByDay(projectedOccurrences, calendar: calendar)
    }

    private let weekdayLabels = [
        String(localized: "一"),
        String(localized: "二"),
        String(localized: "三"),
        String(localized: "四"),
        String(localized: "五"),
        String(localized: "六"),
        String(localized: "日")
    ]

    var body: some View {
        let days = weekDays
        let projMap = projections
        let upcomingByDay = projectedByDay
        let hasAnyDue = days.contains { day in
            let dayStart = calendar.startOfDay(for: day)
            return !(projMap[dayStart]?.dueOnlyMembers.isEmpty ?? true)
                || !(upcomingByDay[dayStart]?.isEmpty ?? true)
        }

        VStack(spacing: 0) {
            Rectangle()
                .fill(Color.holoRule)
                .frame(height: 0.5)

            weekHeader(days: days)
                .fixedSize(horizontal: false, vertical: true)

            Rectangle()
                .fill(Color.holoRule)
                .frame(height: 0.5)

            if hasAnyDue {
                allDayBand(days: days, projections: projMap)
                    .fixedSize(horizontal: false, vertical: true)
                Rectangle()
                    .fill(Color.holoRule)
                    .frame(height: 0.5)
            }

            ScrollView {
                ScrollViewReader { proxy in
                    timeGrid(days: days, projections: projMap)
                        .padding(.top, 8)
                        .padding(.bottom, 120)
                        .onAppear {
                            scrollToStart(using: proxy, days: days, projections: projMap)
                        }
                        .onChange(of: selectedDay) { _, _ in
                            scrollToStart(using: proxy, days: days, projections: projMap)
                        }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 60)
                .onEnded { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    guard abs(dx) > 70, abs(dx) > abs(dy) * 2 else { return }
                    HapticManager.selection()
                    onShiftWeek(dx < 0 ? 1 : -1)
                }
        )
    }

    // MARK: - 顶部 7 列日期头（点按直达单日时间轴）

    private func weekHeader(days: [Date]) -> some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: timeColumnWidth)

            ForEach(Array(days.enumerated()), id: \.element) { index, day in
                let isToday = calendar.isDate(day, inSameDayAs: today)
                Button {
                    HapticManager.selection()
                    onJumpToDay(day)
                } label: {
                    VStack(spacing: 2) {
                        Text(weekdayLabels[index])
                            .font(.system(size: 10, weight: isToday ? .semibold : .regular))
                            .foregroundStyle(isToday ? Color.holoToolAction : Color.holoInkSoft)

                        Text(verbatim: "\(calendar.component(.day, from: day))")
                            .font(.system(size: 12.5, weight: isToday ? .semibold : .regular))
                            .monospacedDigit()
                            .foregroundStyle(isToday ? Color.white : Color.holoInkDeep)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(isToday ? Color.holoToolAction : Color.clear))
                    }
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(format: "%d月%d日，点击进入单日时间轴", calendar.component(.month, from: day), calendar.component(.day, from: day)))
            }
        }
        .padding(.horizontal, horizontalInset)
    }

    // MARK: - 按需 7 列「全天」细带

    private func allDayBand(
        days: [Date],
        projections: [Date: TaskCalendarProjection.DayProjection]
    ) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text(String(localized: "全天"))
                .font(.system(size: 9))
                .foregroundStyle(Color.holoInkSoft)
                .frame(width: timeColumnWidth, alignment: .trailing)
                .padding(.trailing, 4)
                .padding(.top, 2)

            ForEach(days, id: \.self) { day in
                let dues = projections[calendar.startOfDay(for: day)]?.dueOnlyMembers ?? []
                let upcoming = projectedByDay[calendar.startOfDay(for: day)] ?? []
                // 每列最多 2 条：当日截止的真实任务排前面，重复任务的后续期排在后面
                let shownDues = dues.prefix(2)
                let shownUpcoming = upcoming.prefix(2 - shownDues.count)
                let overflowCount = dues.count + upcoming.count - shownDues.count - shownUpcoming.count
                Button {
                    HapticManager.selection()
                    onTapDayColumn(day)
                } label: {
                    VStack(spacing: 2) {
                        ForEach(Array(shownDues)) { member in
                            Text(member.title)
                                .font(.system(size: 8.5))
                                .foregroundStyle(member.completed ? Color.holoInkSoft : Color.holoInkDeep)
                                .strikethrough(member.completed, color: Color.holoInkSoft)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .padding(.leading, 3.5)
                                .padding(.vertical, 1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .overlay(alignment: .leading) {
                                    Rectangle()
                                        .fill(Color.holoChartStone)
                                        .frame(width: 1)
                                }
                        }
                        ForEach(shownUpcoming) { occurrence in
                            upcomingBandItem(occurrence)
                        }
                        if overflowCount > 0 {
                            Text(verbatim: "+\(overflowCount)")
                                .font(.system(size: 8))
                                .monospacedDigit()
                                .foregroundStyle(Color.holoInkSoft)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.leading, 2)
                        }
                    }
                    .padding(.horizontal, 1.5)
                    .frame(maxWidth: .infinity, minHeight: 18, alignment: .topLeading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, horizontalInset)
        .padding(.vertical, 5)
        .background(Color.holoPaperWarm)
    }

    /// 细带里的重复任务后续期：与真实条同一版式，实线色条换成虚线、用浅墨字（见 RepeatOccurrenceDashedBar）
    private func upcomingBandItem(_ occurrence: RepeatOccurrence) -> some View {
        Text(occurrence.title)
            .font(.system(size: 8.5))
            .foregroundStyle(Color.holoInkSoft)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.leading, 3.5)
            .padding(.vertical, 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                RepeatOccurrenceDashedBar(height: 11)
            }
    }

    // MARK: - 24 小时 7 列发丝线时间网格

    private func timeGrid(
        days: [Date],
        projections: [Date: TaskCalendarProjection.DayProjection]
    ) -> some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                ForEach(0..<24, id: \.self) { hour in
                    Text(String(format: "%02d", hour))
                        .font(.system(size: 9))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoInkSoft)
                        .frame(width: timeColumnWidth, height: hourHeight, alignment: .topTrailing)
                        .padding(.trailing, 4)
                        .offset(y: -5)
                        .id("week-hour-\(hour)")
                }
            }

            ForEach(days, id: \.self) { day in
                let isToday = calendar.isDate(day, inSameDayAs: today)
                let planned = projections[calendar.startOfDay(for: day)]?.plannedMembers ?? []
                dayColumn(day: day, isToday: isToday, planned: planned)
            }
        }
        .padding(.horizontal, horizontalInset)
    }

    private func dayColumn(
        day: Date,
        isToday: Bool,
        planned: [TaskRecordSnapshot]
    ) -> some View {
        let nextID: UUID? = isToday
            ? planned.filter { !$0.completed && ($0.plannedStart ?? .distantPast) > now }.first?.id
            : nil

        return ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                ForEach(0..<24, id: \.self) { _ in
                    VStack(spacing: 0) {
                        Rectangle()
                            .fill(Color.holoRule)
                            .frame(height: 0.5)
                        Spacer(minLength: 0)
                    }
                    .frame(height: hourHeight)
                }
            }

            ForEach(planned) { member in
                if let start = member.plannedStart, let end = member.plannedEnd {
                    weekBlock(member: member, start: start, end: end, isNextHot: member.id == nextID)
                }
            }

            if isToday {
                todayNowIndicator
            }
        }
        .frame(maxWidth: .infinity, minHeight: 24 * hourHeight, alignment: .topLeading)
        .background(isToday ? Color.holoToolAction.opacity(0.03) : Color.clear)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(Color.holoRule)
                .frame(width: 0.5)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            HapticManager.selection()
            onTapDayColumn(day)
        }
    }

    private func weekBlock(
        member: TaskRecordSnapshot,
        start: Date,
        end: Date,
        isNextHot: Bool
    ) -> some View {
        let y = TaskTimelineMath.yOffset(
            minutes: TaskTimelineMath.minutesSinceMidnight(start, calendar: calendar),
            hourHeight: hourHeight
        )
        let height = TaskTimelineMath.blockHeight(
            start: start,
            end: end,
            hourHeight: hourHeight,
            minBlockHeight: 26,
            calendar: calendar
        )
        let isDone = member.completed

        return Text(member.title)
            .font(.system(size: 9))
            .foregroundStyle(isDone ? Color.holoInkSoft : Color.holoInkDeep)
            .strikethrough(isDone, color: Color.holoInkSoft)
            .lineLimit(height >= 42 ? 2 : 1)
            .padding(.leading, 4.5)
            .padding(.trailing, 2.5)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
            .background(Color.holoInkDeep.opacity(0.06))
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(isDone ? Color.holoChartStone : (isNextHot ? Color.holoToolAction : Color.holoInkDeep))
                    .frame(width: 2)
            }
            .opacity(isDone ? 0.48 : 1)
            .padding(.horizontal, 1.5)
            .offset(y: y)
    }

    private var todayNowIndicator: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let minutes = TaskTimelineMath.minutesSinceMidnight(context.date, calendar: calendar)
            let y = TaskTimelineMath.yOffset(minutes: minutes, hourHeight: hourHeight)
            HStack(spacing: 0) {
                Circle()
                    .fill(Color.holoToolAction)
                    .frame(width: 6, height: 6)
                    .offset(x: -2.5)
                Rectangle()
                    .fill(Color.holoToolAction)
                    .frame(height: 1.5)
            }
            .offset(y: y - 3)
            .allowsHitTesting(false)
        }
    }

    private func scrollToStart(
        using proxy: ScrollViewProxy,
        days: [Date],
        projections: [Date: TaskCalendarProjection.DayProjection]
    ) {
        let earliestHour = days
            .compactMap { projections[calendar.startOfDay(for: $0)]?.plannedMembers.compactMap(\.plannedStart).min() }
            .min()
            .map { max(0, calendar.component(.hour, from: $0) - 1) } ?? 8
        let targetHour = min(7, earliestHour)
        DispatchQueue.main.async {
            proxy.scrollTo("week-hour-\(targetHour)", anchor: .top)
        }
    }
}
