//
//  TaskPaperCalendarMonthView.swift
//  Holo
//
//  方案 A · 全景大月历：7 列自然周无白卡网格，每格直接展示最多 3 条紧凑任务条
//  （超出显示 +N），今天朱砂实圆，点任意日期弹当天纸感抽屉，左右轻扫翻月。
//

import SwiftUI

struct TaskPaperCalendarMonthView: View {
    let monthAnchor: Date
    let selectedDay: Date
    let today: Date
    let members: [TaskRecordSnapshot]
    let now: Date
    let calendar: Calendar
    let onSelectDay: (Date) -> Void
    let onShiftMonth: (Int) -> Void

    private var gridDays: [Date] {
        TaskCalendarGridModel.monthGridDays(anchor: monthAnchor, calendar: calendar)
    }

    private var projections: [Date: TaskCalendarProjection.DayProjection] {
        TaskCalendarProjection.dayProjections(
            days: gridDays,
            members: members,
            now: now,
            calendar: calendar
        )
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
        let dayList = gridDays
        let projMap = projections
        let rowCount = max(1, dayList.count / 7)

        ScrollView {
            VStack(spacing: 0) {
                weekdayHeader
                    .padding(.horizontal, 10)

                Rectangle()
                    .fill(Color.holoRule)
                    .frame(height: 0.5)
                    .padding(.horizontal, 10)

                VStack(spacing: 0) {
                    ForEach(0..<rowCount, id: \.self) { row in
                        HStack(spacing: 0) {
                            ForEach(0..<7, id: \.self) { col in
                                let index = row * 7 + col
                                if index < dayList.count {
                                    let day = dayList[index]
                                    monthCell(
                                        day: day,
                                        projection: projMap[calendar.startOfDay(for: day)],
                                        isLastColumn: col == 6
                                    )
                                }
                            }
                        }
                        Rectangle()
                            .fill(Color.holoRule)
                            .frame(height: 0.5)
                    }
                }
                .padding(.horizontal, 10)

                Color.clear.frame(height: 120)
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 60)
                .onEnded { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    guard abs(dx) > 70, abs(dx) > abs(dy) * 2 else { return }
                    HapticManager.selection()
                    onShiftMonth(dx < 0 ? 1 : -1)
                }
        )
    }

    private var weekdayHeader: some View {
        HStack(spacing: 0) {
            ForEach(weekdayLabels, id: \.self) { label in
                Text(label)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.holoInkSoft)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
        }
    }

    private func monthCell(
        day: Date,
        projection: TaskCalendarProjection.DayProjection?,
        isLastColumn: Bool
    ) -> some View {
        let isToday = calendar.isDate(day, inSameDayAs: today)
        let isSelected = calendar.isDate(day, inSameDayAs: selectedDay)
        let anchorYM = calendar.dateComponents([.year, .month], from: monthAnchor)
        let dayYM = calendar.dateComponents([.year, .month], from: day)
        let inMonth = anchorYM.year == dayYM.year && anchorYM.month == dayYM.month

        let items = projection?.members ?? []
        let shown = Array(items.prefix(3))
        let extraCount = items.count - shown.count
        let nextTodayID: UUID? = isToday
            ? projection?.plannedMembers
                .filter { !$0.completed && ($0.plannedStart ?? .distantPast) > now }
                .first?.id
            : nil

        return Button {
            HapticManager.selection()
            onSelectDay(day)
        } label: {
            VStack(spacing: 2) {
                Text(verbatim: "\(calendar.component(.day, from: day))")
                    .font(.system(size: 11.5, weight: (isToday || isSelected) ? .semibold : .regular))
                    .monospacedDigit()
                    .foregroundStyle(dayNumberColor(isToday: isToday, isSelected: isSelected))
                    .frame(width: 21, height: 21)
                    .background(
                        Circle().fill(dayCircleFill(isToday: isToday, isSelected: isSelected))
                    )
                    .padding(.top, 4)

                VStack(spacing: 2) {
                    ForEach(shown) { member in
                        eventChip(member, isNextHot: member.id == nextTodayID)
                    }
                    if extraCount > 0 {
                        Text(verbatim: "+\(extraCount)")
                            .font(.system(size: 8.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoInkSoft)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 3)
                    }
                }
                .padding(.horizontal, 2)

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 88, alignment: .top)
            .background(isSelected && !isToday ? Color.holoPaperWarm : Color.clear)
            .opacity(inMonth ? 1 : 0.36)
            .overlay(alignment: .trailing) {
                if !isLastColumn {
                    Rectangle()
                        .fill(Color.holoRule)
                        .frame(width: 0.5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityText(day, count: items.count, isToday: isToday))
    }

    private func eventChip(_ member: TaskRecordSnapshot, isNextHot: Bool) -> some View {
        let isPlanned = member.hasValidPlannedRange
        let isDone = member.completed
        let barColor: Color = isDone
            ? .holoChartStone
            : (isNextHot ? .holoToolAction : (isPlanned ? .holoInkDeep : .holoChartStone))
        return Text(member.title)
            .font(.system(size: 9))
            .foregroundStyle(isDone || !isPlanned ? Color.holoInkSoft : Color.holoInkDeep)
            .strikethrough(isDone, color: Color.holoInkSoft)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.leading, 4.5)
            .padding(.trailing, 2)
            .padding(.vertical, 1.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isPlanned ? Color.holoInkDeep.opacity(0.055) : Color.clear)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(barColor)
                    .frame(width: isPlanned ? 1.5 : 1)
            }
            .opacity(isDone ? 0.5 : 1)
    }

    private func dayNumberColor(isToday: Bool, isSelected: Bool) -> Color {
        if isToday { return .white }
        if isSelected { return .holoToolBackground }
        return .holoInkDeep
    }

    private func dayCircleFill(isToday: Bool, isSelected: Bool) -> Color {
        if isToday { return .holoToolAction }
        if isSelected { return .holoInkDeep }
        return .clear
    }

    private func accessibilityText(_ day: Date, count: Int, isToday: Bool) -> String {
        let month = calendar.component(.month, from: day)
        let dateNum = calendar.component(.day, from: day)
        var parts = [String(format: "%d月%d日", month, dateNum)]
        if count > 0 { parts.append(String(format: "%d项任务", count)) }
        if isToday { parts.append(String(localized: "今天")) }
        return parts.joined(separator: "，")
    }
}
