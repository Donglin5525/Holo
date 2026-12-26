//
//  TaskCalendarRepeatUITestSeeder.swift
//  Holo
//
//  任务日历「重复任务未来期」走查数据播种（2026-12-25）。
//  仅 DEBUG + 启动参数 UITEST_SEED_CALENDAR_REPEAT：幂等创建几条锚在今天的重复任务
//  和一条普通任务，让月 / 周 / 日视图与当天抽屉能看到后续期。配合启动参数
//  -taskPresentation.v2.viewMode calendar -taskPresentation.v1.calendarMode month，进任务页即停在月历。
//  走查入口是启动参数，不进任何用户可见界面（设计规范「App 内不加调试入口」）。
//

#if DEBUG
import CoreData
import Foundation

@MainActor
enum TaskCalendarRepeatUITestSeeder {

    static let launchArgument = "UITEST_SEED_CALENDAR_REPEAT"

    /// 等任务仓库就绪后播种，新建了数据才广播一次变更让页面重读
    static func seedIfNeeded(repository: TodoRepository) async {
        guard ProcessInfo.processInfo.arguments.contains(launchArgument) else { return }
        // 仓库由任务页在数据层就绪后 setup；这里只等它就绪，不直连数据栈
        for _ in 0..<100 where !repository.isReady {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard repository.isReady, seed(in: repository.context) else { return }
        NotificationCenter.default.post(name: .todoDataDidChange, object: nil)
    }

    /// - Returns: 是否新建了数据（已建过则不重复建）
    @discardableResult
    private static func seed(in context: NSManagedObjectContext) -> Bool {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        func at(_ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(bySettingHour: hour, minute: minute, second: 0, of: today) ?? today
        }

        var created = false
        func makeTask(
            _ title: String,
            due: Date,
            isAllDay: Bool = false,
            plannedStart: Date? = nil,
            plannedEnd: Date? = nil,
            rule: ((RepeatRule) -> Void)? = nil
        ) {
            let request = TodoTask.fetchRequest()
            request.predicate = NSPredicate(format: "title == %@ AND deletedAt == nil", title)
            request.fetchLimit = 1
            guard ((try? context.fetch(request)) ?? []).isEmpty else { return }
            let task = TodoTask.create(
                in: context, title: title, dueDate: due, isAllDay: isAllDay,
                plannedStart: plannedStart, plannedEnd: plannedEnd
            )
            if let rule {
                rule(RepeatRule.create(in: context, type: .daily, task: task))
            }
            created = true
        }

        // 每天 · 定时
        makeTask("晨间复盘", due: at(8)) { $0.repeatType = .daily; $0.repeatInterval = 1 }
        // 每天 · 全天
        makeTask("拉伸", due: today, isAllDay: true) { $0.repeatType = .daily; $0.repeatInterval = 1 }
        // 每天 · 带计划时段（当天抽屉里显示「07:00–07:30」）
        makeTask("晨跑", due: at(9), plannedStart: at(7), plannedEnd: at(7, 30)) { $0.repeatType = .daily; $0.repeatInterval = 1 }
        // 每周 · 今天是周几就每周同一天
        makeTask("周会", due: at(10)) { $0.repeatType = .weekly; $0.repeatInterval = 1 }
        // 工作日
        makeTask("日报", due: at(18)) {
            $0.repeatType = .custom
            $0.weekdaysArray = [.monday, .tuesday, .wednesday, .thursday, .friday]
        }
        // 每月 · 今天几号就每月几号
        makeTask("月度复盘", due: at(20)) {
            $0.repeatType = .monthly
            $0.monthDay = Int16(calendar.component(.day, from: today))
        }
        // 普通任务（不重复），用来和后续期对比
        makeTask("交周报", due: calendar.date(byAdding: .day, value: 2, to: at(14)) ?? at(14))

        guard created else { return false }
        do {
            try context.save()
        } catch {
            context.rollback()
            return false
        }
        return true
    }
}
#endif
