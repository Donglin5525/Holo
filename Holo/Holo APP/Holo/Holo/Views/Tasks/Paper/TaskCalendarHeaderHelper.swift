//
//  TaskCalendarHeaderHelper.swift
//  Holo
//
//  日历刊头文案计算与「按清单筛选」子菜单（从 TaskExperienceView 拆出，
//  保持宿主 View struct 低于 View Weight Guard 1400 行警戒线，不增加外层容器层级）。
//

import SwiftUI

enum TaskCalendarHeaderHelper {

    static func masthead(
        mode: TaskCalendarMode,
        day: Date,
        isToday: Bool,
        isCurrentWeek: Bool,
        calendar: Calendar
    ) -> (kicker: String, title: String) {
        let month = calendar.component(.month, from: day)
        let dateNum = calendar.component(.day, from: day)
        let year = calendar.component(.year, from: day)

        switch mode {
        case .day:
            let wdSymbols = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
            let wdIdx = max(0, min(6, calendar.component(.weekday, from: day) - 1))
            let kicker = String(format: "%d 月 %d 日 · %@", month, dateNum, wdSymbols[wdIdx])
            let title = isToday
                ? String(localized: "今天")
                : String(format: "%d 月 %d 日", month, dateNum)
            return (kicker, title)
        case .week:
            let days = TaskCalendarGridModel.weekDays(around: day, calendar: calendar)
            guard let start = days.first, let end = days.last else {
                return (String(format: "%d 年", year), String(localized: "本周"))
            }
            let sm = calendar.component(.month, from: start)
            let sd = calendar.component(.day, from: start)
            let em = calendar.component(.month, from: end)
            let ed = calendar.component(.day, from: end)
            let ey = calendar.component(.year, from: end)
            let kicker = sm == em
                ? String(format: "%d 月 %d 日 – %d 日 · %d 年", sm, sd, ed, ey)
                : String(format: "%d/%d – %d/%d · %d 年", sm, sd, em, ed, ey)
            let weekNum = Calendar(identifier: .iso8601).component(.weekOfYear, from: day)
            let title = isCurrentWeek
                ? String(localized: "本周")
                : String(localized: "第 \(weekNum) 周")
            return (kicker, title)
        case .month:
            return (String(format: "%d 年", year), String(format: "%d 月", month))
        }
    }

    static func filterLabel(
        for filter: TaskCalendarListFilter,
        repository: TodoRepository
    ) -> String? {
        switch filter {
        case .all:
            return nil
        case .inbox:
            return String(localized: "收件箱")
        case .list(let listID):
            return repository.findList(by: listID)?.name
        }
    }

    @MainActor
    static func step(_ session: TaskPresentationSession, direction: Int) {
        HapticManager.selection()
        switch session.calendarMode {
        case .day: session.shiftDay(direction: direction)
        case .week: session.shiftWeek(direction: direction)
        case .month: session.shiftMonth(direction: direction)
        }
    }

    struct HeaderConfig {
        var kicker: String?
        var onStepBackward: (() -> Void)?
        var onStepForward: (() -> Void)?
        var activeMode: TaskCalendarMode?
        var onSelectMode: ((TaskCalendarMode) -> Void)?
        var showsBackToToday: Bool
        var onGoToday: (() -> Void)?
        var filterLabel: String?
        var onClearFilter: (() -> Void)?
    }

    @MainActor
    static func config(
        isCalendar: Bool,
        session: TaskPresentationSession,
        repository: TodoRepository,
        calendar: Calendar
    ) -> HeaderConfig {
        guard isCalendar else {
            return HeaderConfig(showsBackToToday: false)
        }
        let m = masthead(
            mode: session.calendarMode,
            day: session.selectedDay,
            isToday: session.isTodaySelected,
            isCurrentWeek: session.isCurrentWeekSelected,
            calendar: calendar
        )
        return HeaderConfig(
            kicker: m.kicker,
            onStepBackward: { step(session, direction: -1) },
            onStepForward: { step(session, direction: 1) },
            activeMode: session.calendarMode,
            onSelectMode: { mode in
                guard session.calendarMode != mode else { return }
                HapticManager.selection()
                withAnimation(HoloAnimation.quick) { session.calendarMode = mode }
            },
            showsBackToToday: session.needsBackToToday,
            onGoToday: { HapticManager.selection(); session.goToday() },
            filterLabel: filterLabel(for: session.calendarListFilter, repository: repository),
            onClearFilter: { HapticManager.selection(); session.calendarListFilter = .all }
        )
    }
}

struct TaskCalendarFilterMenu: View {
    let repository: TodoRepository
    @ObservedObject var session: TaskPresentationSession

    var body: some View {
        Menu {
            Button {
                HapticManager.selection()
                session.calendarListFilter = .all
            } label: {
                if session.calendarListFilter == .all {
                    Label(String(localized: "全部任务"), systemImage: "checkmark")
                } else {
                    Text(String(localized: "全部任务"))
                }
            }
            Button {
                HapticManager.selection()
                session.calendarListFilter = .inbox
            } label: {
                if session.calendarListFilter == .inbox {
                    Label(String(localized: "收件箱"), systemImage: "checkmark")
                } else {
                    Text(String(localized: "收件箱"))
                }
            }
            let lists = repository.allActiveLists().renderable
            if !lists.isEmpty {
                Divider()
                ForEach(lists, id: \.id) { list in
                    Button {
                        HapticManager.selection()
                        session.calendarListFilter = .list(list.id)
                    } label: {
                        if session.calendarListFilter == .list(list.id) {
                            Label(list.name, systemImage: "checkmark")
                        } else {
                            Text(list.name)
                        }
                    }
                }
            }
        } label: {
            Label(String(localized: "按清单筛选"), systemImage: "line.3.horizontal.decrease")
        }
    }
}
