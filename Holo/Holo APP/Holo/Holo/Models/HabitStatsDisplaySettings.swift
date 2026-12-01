//
//  HabitStatsDisplaySettings.swift
//  Holo
//
//  统计页展示习惯的持久化配置
//  管理哪些习惯出现在统计页及其排序
//

import Foundation
import Combine

extension Notification.Name {
    static let habitWeekStartDidChange = Notification.Name("habitWeekStartDidChange")
}

@MainActor
final class HabitStatsDisplaySettings: ObservableObject {

    // MARK: - Singleton

    static let shared = HabitStatsDisplaySettings(weekStartDefaults: sharedWeekDefaults)

    // MARK: - Published Properties

    @Published private(set) var visibleHabitIds: [UUID]
    @Published private(set) var orderedHabitIds: [UUID]
    @Published private(set) var dashboardVisibleHabitIds: [UUID]
    @Published private(set) var weekStartDay: Weekday

    // MARK: - Properties

    private let userDefaults: UserDefaults
    private let weekStartDefaults: UserDefaults
    private let visibleKey = "habit.stats.visible.ids"
    private let orderKey = "habit.stats.order.ids"
    private let dashboardVisibleKey = "habit.dashboard.visible.ids"
    private nonisolated static let weekStartKey = "habit.stats.weekStartDay"
    private nonisolated static var sharedWeekDefaults: UserDefaults {
        UserDefaults(suiteName: CoreDataStack.appGroupIdentifier) ?? .standard
    }
    /// 2026-10 重构：旧键空数组语义是「显示全部」，无法表达「全部关闭」。
    /// 用户主动保存过展示设置后写入配置标记，此后空数组 = 全部关闭。
    /// 无标记的存量用户完全走旧逻辑，零迁移。
    private let visibleConfiguredKey = "habit.stats.visibility.configured.v1"
    private let dashboardConfiguredKey = "habit.dashboard.visibility.configured.v1"

    // MARK: - Initialization

    init(userDefaults: UserDefaults = .standard, weekStartDefaults: UserDefaults? = nil) {
        let weekStartDefaults = weekStartDefaults ?? userDefaults
        self.userDefaults = userDefaults
        self.weekStartDefaults = weekStartDefaults
        self.visibleHabitIds = Self.loadUUIDs(forKey: visibleKey, from: userDefaults)
        self.orderedHabitIds = Self.loadUUIDs(forKey: orderKey, from: userDefaults)
        self.dashboardVisibleHabitIds = Self.loadUUIDs(forKey: dashboardVisibleKey, from: userDefaults)
        self.weekStartDay = Self.storedWeekStartDay(in: weekStartDefaults)
    }

    // MARK: - Public Methods

    var weekCalendar: Calendar { Self.weekCalendar(in: weekStartDefaults) }

    /// 后台快照只读已保存的配置，不跨队列访问界面观察对象。
    nonisolated static func storedWeekCalendar() -> Calendar {
        weekCalendar(in: sharedWeekDefaults)
    }

    private nonisolated static func weekCalendar(in userDefaults: UserDefaults) -> Calendar {
        var calendar = Calendar.current
        calendar.firstWeekday = storedWeekStartDay(in: userDefaults).rawValue
        return calendar
    }

    private nonisolated static func storedWeekStartDay(in userDefaults: UserDefaults) -> Weekday {
        Weekday(rawValue: userDefaults.integer(forKey: weekStartKey)) ?? .monday
    }

    func setWeekStartDay(_ day: Weekday) {
        guard weekStartDay != day else { return }
        weekStartDefaults.set(day.rawValue, forKey: Self.weekStartKey)
        weekStartDay = day
        if self === Self.shared {
            NotificationCenter.default.post(name: .habitWeekStartDidChange, object: self)
        }
    }

    static func orderedWeekdays(in calendar: Calendar) -> [Weekday] {
        let days = Weekday.allCases
        let startIndex = calendar.firstWeekday - 1
        return Array(days.dropFirst(startIndex) + days.prefix(startIndex))
    }

    static func weekdayColumn(for date: Date, calendar: Calendar) -> Int {
        (calendar.component(.weekday, from: date) - calendar.firstWeekday + 7) % 7
    }

    func setVisibleHabitIds(_ ids: [UUID]) {
        visibleHabitIds = ids
        save(ids, forKey: visibleKey)
        userDefaults.set(true, forKey: visibleConfiguredKey)
    }

    func setOrderedHabitIds(_ ids: [UUID]) {
        orderedHabitIds = ids
        save(ids, forKey: orderKey)
    }

    func setDashboardVisibleHabitIds(_ ids: [UUID]) {
        dashboardVisibleHabitIds = ids
        save(ids, forKey: dashboardVisibleKey)
        userDefaults.set(true, forKey: dashboardConfiguredKey)
    }

    // MARK: - 有效展示集合（全关闭兼容的唯一出口）

    /// 统计展示的有效习惯集合。
    /// - Returns: nil = 显示全部（旧语义，新建习惯自然出现）；[] = 显式全部关闭；非空 = 指定集合。
    func effectiveStatsVisibleIds() -> [UUID]? {
        Self.effectiveIds(raw: visibleHabitIds, configured: userDefaults.bool(forKey: visibleConfiguredKey))
    }

    /// 今日看板的有效习惯集合。语义同上。
    func effectiveDashboardVisibleIds() -> [UUID]? {
        Self.effectiveIds(raw: dashboardVisibleHabitIds, configured: userDefaults.bool(forKey: dashboardConfiguredKey))
    }

    /// 兼容读取：未配置时维持旧「空数组=全部」；已配置后忠实呈现空数组。
    private static func effectiveIds(raw: [UUID], configured: Bool) -> [UUID]? {
        if configured { return raw }
        return raw.isEmpty ? nil : raw
    }

    /// 显式全部关闭时新建习惯不擅自开启；其余沿用既有「非空白名单自动纳入」。
    func addDashboardHabitIfNeeded(_ id: UUID) {
        if userDefaults.bool(forKey: dashboardConfiguredKey), dashboardVisibleHabitIds.isEmpty {
            return
        }
        guard !dashboardVisibleHabitIds.isEmpty else { return }
        guard !dashboardVisibleHabitIds.contains(id) else { return }
        setDashboardVisibleHabitIds(dashboardVisibleHabitIds + [id])
    }

    func moveHabit(fromOffsets: IndexSet, toOffset: Int) {
        var copy = orderedHabitIds
        let items = fromOffsets.sorted().reversed().map { copy.remove(at: $0) }.reversed()
        let insertAt = min(toOffset, copy.count)
        copy.insert(contentsOf: items, at: insertAt)
        setOrderedHabitIds(copy)
    }

    // MARK: - Private Methods

    private func save(_ ids: [UUID], forKey key: String) {
        userDefaults.set(ids.map(\.uuidString), forKey: key)
    }

    private static func loadUUIDs(forKey key: String, from defaults: UserDefaults) -> [UUID] {
        (defaults.stringArray(forKey: key) ?? []).compactMap(UUID.init(uuidString:))
    }
}
