//
//  WeekView.swift
//  Holo
//
//  周视图 — 展示当前一周 7 天的日期与迷你柱（2026-11-30 财务首页 v2：
//  不写金额、不整排红字；柱高 / 红柱规则见 LedgerBarScale）
//  支持左右滑动切换上/下周
//

import SwiftUI

struct WeekView: View {
    @ObservedObject var calendarState: CalendarState
    
    /// 滑动偏移量（手指跟随）
    @State private var swipeOffset: CGFloat = 0
    @State private var horizontalGestureLock = HorizontalGestureLock()
    
    /// 当前周的 7 天
    private var weekDays: [Date] {
        CalendarGridGenerator.generateWeekDays(from: calendarState.currentWeekStart)
    }
    
    var body: some View {
        // 周条会跨月（如 11/30 ~ 12/6）：每个日子按自己所在月的口径算柱，且跨月日也画柱
        var scales: [Date: LedgerBarScale] = [:]
        for day in weekDays where scales[day.startOfMonth] == nil {
            scales[day.startOfMonth] = LedgerBarScale(summaries: calendarState.dailySummaries, month: day)
        }
        return VStack(spacing: 4) {
            // 星期标题行
            HStack(spacing: 0) {
                ForEach(CalendarDateFormatter.weekdaySymbols, id: \.self) { sym in
                    Text(sym)
                        .font(.system(size: 11))
                        .foregroundColor(.holoToolTextSecondary)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 4)
            
            // 日期行（带左右滑动）
            HStack(spacing: 0) {
                ForEach(weekDays, id: \.self) { day in
                    let summary = calendarState.dailySummaries[day.startOfDay]
                    DayCellView(
                        date: day,
                        summary: summary,
                        isSelected: day.isSameDay(as: calendarState.selectedDate),
                        isCurrentMonth: true,
                        style: .week,
                        mark: scales[day.startOfMonth]?.mark(for: summary?.totalExpense ?? 0),
                        onTap: { calendarState.selectDate(day) }
                    )
                }
            }
            .padding(.horizontal, 4)
            .offset(x: swipeOffset)
            .gesture(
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
                        let threshold: CGFloat = 40
                        if v.translation.width < -threshold {
                            performWeekSwipe(forward: true)
                        } else if v.translation.width > threshold {
                            performWeekSwipe(forward: false)
                        } else {
                            withAnimation(HoloAnimation.snappy) { swipeOffset = 0 }
                        }
                        horizontalGestureLock.reset()
                    }
            )
        }
        .padding(.top, 4)
        .padding(.bottom, 2)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
    
    /// 两阶段动画：快速滑出 → 更新数据 → 弹入（减少动态效果时直接切换周）
    private func performWeekSwipe(forward: Bool) {
        if !HoloScreenTransitionMetrics.allowsMovement {
            if forward { calendarState.goToNextWeek() }
            else { calendarState.goToPreviousWeek() }
            swipeOffset = 0
            return
        }
        let slideOut: CGFloat = forward ? -holoScreenWidth() * 0.3 : holoScreenWidth() * 0.3
        withAnimation(HoloAnimation.enter) { swipeOffset = slideOut }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            if forward { calendarState.goToNextWeek() }
            else { calendarState.goToPreviousWeek() }
            swipeOffset = -slideOut
            withAnimation(HoloAnimation.snappy) { swipeOffset = 0 }
        }
    }
}
