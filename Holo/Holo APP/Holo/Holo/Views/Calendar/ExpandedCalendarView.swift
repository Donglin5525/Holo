//
//  ExpandedCalendarView.swift
//  Holo
//
//  下拉展开的月历网格 — 仅支持左右滑动切换月份
//  2026-11-30 财务首页 v2：月历头一行（只显示走势小柱），格子无底色无描边
//

import SwiftUI

struct ExpandedCalendarView: View {
    @ObservedObject var calendarState: CalendarState

    @State private var swipeOffset: CGFloat = 0
    @State private var horizontalGestureLock = HorizontalGestureLock()

    /// 是否显示年月选择器
    @State private var showMonthYearPicker: Bool = false

    /// 月历网格（含上下月补位）
    private var gridDates: [Date] {
        CalendarGridGenerator.generateGrid(for: calendarState.currentMonth)
    }

    /// 网格行数
    private var rowCount: Int { gridDates.count / 7 }

    private static let titleFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "y 年 M 月"
        return f
    }()

    var body: some View {
        let scale = LedgerBarScale(summaries: calendarState.dailySummaries, month: calendarState.currentMonth)
        let dates = gridDates
        return VStack(spacing: 0) {
            monthHeader
                .frame(height: LedgerCalendarLayout.headerHeight)
                .padding(.top, LedgerCalendarLayout.headerTopPadding)
                .padding(.horizontal, HoloSpacing.page)

            weekdayRow
                .padding(.horizontal, 4)

            // 月历网格（用 VStack+HStack 替代 LazyVGrid 以避免掉帧）
            VStack(spacing: 0) {
                ForEach(0..<rowCount, id: \.self) { row in
                    HStack(spacing: 0) {
                        ForEach(0..<7, id: \.self) { col in
                            let idx = row * 7 + col
                            if idx < dates.count {
                                dayCell(dates[idx], scale: scale)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 4)
            .offset(x: swipeOffset)
            .gesture(monthSwipeGesture)
        }
        .padding(.bottom, LedgerCalendarLayout.bottomPadding)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        // 年月快速选择器弹窗
        .sheet(isPresented: $showMonthYearPicker) {
            let cal = Calendar.current
            let year = cal.component(.year, from: calendarState.currentMonth)
            let month = cal.component(.month, from: calendarState.currentMonth)
            MonthYearPickerView(
                currentYear: year,
                currentMonth: month,
                onConfirm: { y, m in
                    calendarState.jumpToMonth(year: y, month: m)
                    showMonthYearPicker = false
                },
                onCancel: { showMonthYearPicker = false }
            )
            .presentationDetents([.height(320)])
            .presentationDragIndicator(.hidden)
        }
    }

    // MARK: - 子视图

    /// 「2026 年 11 月」（点开年月选择器）
    private var monthHeader: some View {
        HStack(spacing: HoloSpacing.sm) {
            Button { showMonthYearPicker = true } label: {
                Text(verbatim: Self.titleFormatter.string(from: calendarState.currentMonth))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.holoToolText)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HoloPressStyle())

            Spacer(minLength: HoloSpacing.sm)
        }
    }

    private var weekdayRow: some View {
        HStack(spacing: 0) {
            ForEach(CalendarDateFormatter.weekdaySymbols, id: \.self) { sym in
                Text(sym)
                    .font(.system(size: 11))
                    .foregroundColor(.holoToolTextSecondary)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 3)
        .frame(height: LedgerCalendarLayout.weekdayRowHeight)
    }

    private func dayCell(_ day: Date, scale: LedgerBarScale) -> some View {
        let summary = calendarState.dailySummaries[day.startOfDay]
        return DayCellView(
            date: day,
            summary: summary,
            isSelected: day.isSameDay(as: calendarState.selectedDate),
            isCurrentMonth: day.isSameMonth(as: calendarState.currentMonth),
            style: .ledgerMonth,
            mark: scale.mark(for: summary?.totalExpense ?? 0),
            onTap: { calendarState.selectDate(day) },
            onLongPress: { calendarState.longPressDate = day }
        )
    }

    private var monthSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 20)
            .onChanged { value in
                switch horizontalGestureLock.update(translation: value.translation) {
                case .horizontal:
                    swipeOffset = value.translation.width * 0.3
                case .vertical:
                    swipeOffset = 0
                case .undecided:
                    break
                }
            }
            .onEnded { v in
                guard horizontalGestureLock.axis == .horizontal else {
                    swipeOffset = 0
                    horizontalGestureLock.reset()
                    return
                }
                if v.translation.width < -40 { performMonthSwipe(forward: true) }
                else if v.translation.width > 40 { performMonthSwipe(forward: false) }
                else { withAnimation(HoloAnimation.snappy) { swipeOffset = 0 } }
                horizontalGestureLock.reset()
            }
    }

    /// 两阶段月切换动画（减少动态效果时直接切换月）
    private func performMonthSwipe(forward: Bool) {
        if !HoloScreenTransitionMetrics.allowsMovement {
            if forward { calendarState.goToNextMonth() }
            else { calendarState.goToPreviousMonth() }
            swipeOffset = 0
            return
        }
        let slide: CGFloat = forward ? -holoScreenWidth() * 0.3 : holoScreenWidth() * 0.3
        withAnimation(HoloAnimation.enter) { swipeOffset = slide }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            if forward { calendarState.goToNextMonth() }
            else { calendarState.goToPreviousMonth() }
            swipeOffset = -slide
            withAnimation(HoloAnimation.snappy) { swipeOffset = 0 }
        }
    }
}
