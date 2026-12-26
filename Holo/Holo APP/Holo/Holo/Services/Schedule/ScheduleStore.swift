#if canImport(UIKit)
#else
import AppKit
#endif
//
//  ScheduleStore.swift
//  Holo
//
//  系统日历只读服务（一期）
//  - 完全访问权限申请与状态流
//  - 日历来源管理（用户勾选哪些日历进 Holo）
//  - 双窗口读取：活跃窗口（前后3个月常驻）+ 任意日按需拉取（回放用）
//  - EKEventStoreChanged 无差别广播 → 防抖后重拉
//  - 日程完成态（单场实例粒度，仅本地）
//

import Foundation
import EventKit
import CoreData
import Combine
import SwiftUI

@MainActor
final class ScheduleStore: ObservableObject {

    static let shared = ScheduleStore()

    // MARK: - Published 状态

    /// 权限状态（.fullAccess 才可读日程）；authorizationStatus(for:) 为类方法，激活后刷新
    @Published private(set) var authorizationStatus: EKAuthorizationStatus = .notDetermined
    /// 活跃窗口内、已勾选日历的日程（含完成态标记）
    @Published private(set) var schedules: [ScheduleItem] = []
    /// 设备上全部日历（设置页勾选用）
    @Published private(set) var availableCalendars: [ScheduleCalendarInfo] = []
    /// 完成态：外部标识 → 已完成的发生日集合
    @Published private(set) var completedDays: [String: Set<Date>] = [:]

    // MARK: - 用户设置

    /// 总开关（设置页「日历」入口）
    @AppStorage("com.holo.schedule.enabled") var isEnabled: Bool = false
    /// 勾选的日历 id 集合（JSON 数组）
    @AppStorage("com.holo.schedule.selectedCalendarIds") private var selectedCalendarIdsJSON: String = "[]"
    /// 用户是否手动配置过勾选：区分「从未配置」与「主动全不选」，后者不可被默认值覆盖
    @AppStorage("com.holo.schedule.selectionConfigured") private var selectionConfigured: Bool = false

    private var selectedCalendarIds: Set<String> {
        get {
            guard let data = selectedCalendarIdsJSON.data(using: .utf8),
                  let ids = try? JSONDecoder().decode([String].self, from: data) else { return [] }
            return Set(ids)
        }
        set {
            if let data = try? JSONEncoder().encode(Array(newValue)) {
                selectedCalendarIdsJSON = String(data: data, encoding: .utf8) ?? "[]"
            }
        }
    }

    // MARK: - 常量

    /// 活跃窗口半径（月）：前后各 3 个月常驻缓存
    static let activeWindowMonths = 3
    /// 变更通知防抖间隔
    private static let changeDebounceInterval: TimeInterval = 0.8

    // MARK: - 私有

    private var eventStore: EKEventStore?
    private var changeObserver: NSObjectProtocol?
    private var debounceTask: Task<Void, Never>?
    private let calendar = Calendar.current

    private init() {
        // 总开关打开时自动激活（冷启动恢复）
        if isEnabled {
            Task { await activate() }
        }
        // 回前台：权限可能在外部被改；后台期间日历可能有变更而变更通知未必送达 → 双兜底
        #if canImport(UIKit)
        let willEnterForeground = UIApplication.willEnterForegroundNotification
        #else
        let willEnterForeground = NSApplication.willBecomeActiveNotification
        #endif
        NotificationCenter.default.addObserver(
            forName: willEnterForeground,
            object: nil, queue: .main
        ) { [weak self] _ in
            let owner = self
            Task { @MainActor in
                guard let owner else { return }
                owner.refreshAuthorizationStatus()
                if owner.isEnabled, owner.authorizationStatus == .fullAccess {
                    owner.scheduleReload()
                    ScheduleSyncEngine.shared.reconcileNow()
                }
            }
        }
    }

    /// 供 EventKitUI 呈现原始日程用（makeUIViewController 在主线程调用，EKEventStore 本身线程安全）
    nonisolated static var sharedEventStore: EKEventStore? {
        MainActor.assumeIsolated {
            shared.eventStore
        }
    }

    /// 供 Agent 数据源判定可用性（未开启/未授权返回 false → 工具层转空态）
    var isAvailableForAgent: Bool {
        isEnabled && authorizationStatus == .fullAccess && eventStore != nil
    }

    /// 供同步引擎取得可用 eventStore（含后台初始化）
    func ensureEventStoreForSync() async -> EKEventStore? {
        await ensureEventStore()
    }

    // 单例随 App 生命周期存活，无需 deinit 清理观察者

    // MARK: - 激活与权限

    /// 打开总开关后的入口：初始化 store → 申请权限 → 拉取
    func enable() async {
        isEnabled = true
        await activate()
    }

    func disable() {
        isEnabled = false
        schedules = []
        availableCalendars = []
        stopObservingChanges()
    }

    private func activate() async {
        guard await ensureEventStore() != nil else { return }
        if EKEventStore.authorizationStatus(for: .event) == .notDetermined {
            let granted = await requestFullAccess()
            if !granted { return }
        }
        refreshAuthorizationStatus()
        guard authorizationStatus == .fullAccess else { return }
        applyDefaultSelectionIfNeeded()
        refreshCalendars()
        await reloadActiveWindow()
        startObservingChanges()
        // 写入引擎随激活就绪后首次对账
        ScheduleSyncEngine.shared.reconcileNow()
    }

    /// EKEventStore 初始化可达数百毫秒，放后台队列，不卡调用方
    private func ensureEventStore() async -> EKEventStore? {
        if let eventStore { return eventStore }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let store = EKEventStore()
                Task { @MainActor in
                    self.eventStore = store
                    continuation.resume(returning: store)
                }
            }
        }
    }

    @discardableResult
    private func requestFullAccess() async -> Bool {
        guard let store = await ensureEventStore() else { return false }
        let granted = (try? await store.requestFullAccessToEvents()) ?? false
        authorizationStatus = EKEventStore.authorizationStatus(for: .event)
        return granted
    }

    /// 权限被拒后的再次申请入口（设置页「去系统设置开启」之外的重试通道）
    func requestAccessAgain() async {
        guard await ensureEventStore() != nil else { return }
        if EKEventStore.authorizationStatus(for: .event) == .notDetermined {
            _ = await requestFullAccess()
            if authorizationStatus == .fullAccess {
                await activate()
            }
            return
        }
        // denied 状态下系统不再弹窗，只能引导去系统设置
        refreshAuthorizationStatus()
    }

    private func refreshAuthorizationStatus() {
        guard eventStore != nil else {
            authorizationStatus = .notDetermined
            return
        }
        authorizationStatus = EKEventStore.authorizationStatus(for: .event)
        // 权限被收回 → 日程展示自动隐退，不报错
        if authorizationStatus != .fullAccess {
            schedules = []
        }
    }

    // MARK: - 日历来源

    /// 首次开启时默认勾选：非订阅、非系统生日日历；用户手动配置过（含全不选）后不再补写
    private func applyDefaultSelectionIfNeeded() {
        guard !selectionConfigured, let store = eventStore else { return }
        let current = selectedCalendarIds
        guard current.isEmpty else { return }
        selectedCalendarIds = defaultSelectedCalendarIds(from: store.calendars(for: .event))
    }

    private func defaultSelectedCalendarIds(from calendars: [EKCalendar]) -> Set<String> {
        Set(calendars.filter { cal in
            cal.source.sourceType != .subscribed
                && cal.title != "Birthdays"
                && cal.title != "生日"
        }.map(\.calendarIdentifier))
    }

    func refreshCalendars() {
        guard let store = eventStore, authorizationStatus == .fullAccess else {
            availableCalendars = []
            return
        }
        availableCalendars = store.calendars(for: .event)
            .map { cal in
                ScheduleCalendarInfo(
                    id: cal.calendarIdentifier,
                    title: cal.title,
                    color: Color(cal.cgColor),
                    isSubscribed: cal.source.sourceType == .subscribed,
                    isHolo: cal.title == ScheduleSyncEngine.holoCalendarTitle && cal.allowsContentModifications,
                    sourceTitle: cal.source.title,
                    isSelected: selectedCalendarIds.contains(cal.calendarIdentifier)
                )
            }
            // 语义序：Holo 专属 → 各账户日历（按来源名）→ 订阅垫底；组内按名称。
            // 同一来源保持连续，选择页按连续段分组渲染。
            .sorted { a, b in
                let rankA = a.isHolo ? 0 : (a.isSubscribed ? 2 : 1)
                let rankB = b.isHolo ? 0 : (b.isSubscribed ? 2 : 1)
                if rankA != rankB { return rankA < rankB }
                if a.sourceTitle != b.sourceTitle { return a.sourceTitle < b.sourceTitle }
                return a.title < b.title
            }
    }

    func toggleCalendarSelection(_ id: String) {
        var ids = selectedCalendarIds
        if ids.contains(id) {
            ids.remove(id)
        } else {
            ids.insert(id)
        }
        selectedCalendarIds = ids
        selectionConfigured = true
        refreshCalendars()
        Task { await reloadActiveWindow() }
    }

    /// 组级勾选（选择页组头「全选 / 全不选」）
    func setSelection(_ ids: [String], selected: Bool) {
        var set = selectedCalendarIds
        if selected {
            ids.forEach { set.insert($0) }
        } else {
            ids.forEach { set.remove($0) }
        }
        selectedCalendarIds = set
        selectionConfigured = true
        refreshCalendars()
        Task { await reloadActiveWindow() }
    }

    private var selectedEKCalendars: [EKCalendar]? {
        guard let store = eventStore else { return nil }
        let all = store.calendars(for: .event)
        let selected = all.filter { selectedCalendarIds.contains($0.calendarIdentifier) }
        return selected.isEmpty ? nil : selected
    }

    // MARK: - 读取（双窗口）

    /// 活跃窗口：今天前后各 3 个月，常驻 @Published schedules
    func reloadActiveWindow() async {
        guard isEnabled, authorizationStatus == .fullAccess, let store = eventStore else {
            schedules = []
            return
        }
        let now = Date()
        let start = calendar.date(byAdding: .month, value: -Self.activeWindowMonths, to: now) ?? now
        let end = calendar.date(byAdding: .month, value: Self.activeWindowMonths, to: now) ?? now
        schedules = await fetchItems(from: start, to: end, store: store)
    }

    /// 回放按需拉取：任意历史/未来日，结果不常驻（三期长廊回放与 Agent 查询用）
    func fetchSchedules(onDay day: Date) async -> [ScheduleItem] {
        guard isEnabled, authorizationStatus == .fullAccess, let store = eventStore else { return [] }
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? day
        return await fetchItems(from: start, to: end, store: store)
    }

    // MARK: - HoloAI 只读读取（含 Holo 专属日历）

    /// 日历接入状态
    enum AccessState: Equatable {
        case available
        /// 设置里未开启日历
        case disabled
        /// 未授权，或授权被收回
        case unauthorized
    }

    var accessState: AccessState {
        guard isEnabled else { return .disabled }
        guard authorizationStatus == .fullAccess, eventStore != nil else { return .unauthorized }
        return .available
    }

    /// 读取 [start, end) 内的日程：用户勾选的日历 ∪ Holo 专属日历。
    /// Holo 专属日历恒并入——它是任务镜像事件的落点，AI 判断「这条事件能否调整」不应被展示用的勾选影响。
    func fetchEventsIncludingHoloCalendar(from start: Date, to end: Date) async -> [ScheduleItem] {
        guard accessState == .available, let store = eventStore else { return [] }
        let selected = await fetchItems(from: start, to: end, store: store)
        let holoCalendars = store.calendars(for: .event).filter { Self.isHoloCalendar($0) }
        guard !holoCalendars.isEmpty else { return selected }
        let holoEvents = await Task.detached(priority: .userInitiated) {
            let predicate = store.predicateForEvents(withStart: start, end: end, calendars: holoCalendars)
            return store.events(matching: predicate).map(ScheduleItem.init)
        }.value
        let selectedIdentifiers = Set(selected.map(\.eventIdentifier))
        return (selected + holoEvents.filter { !selectedIdentifiers.contains($0.eventIdentifier) })
            .sorted { $0.startDate < $1.startDate }
    }

    /// Holo 专属日历判定（与同步引擎找日历、设置页标注同一口径）
    static func isHoloCalendar(_ calendar: EKCalendar) -> Bool {
        calendar.title == ScheduleSyncEngine.holoCalendarTitle && calendar.allowsContentModifications
    }

    /// 当前 Holo 专属日历的标识集合（直接问 EventKit，不依赖设置页刷新过的缓存）
    func holoCalendarIdentifiers() -> Set<String> {
        guard let store = eventStore else { return [] }
        return Set(store.calendars(for: .event).filter { Self.isHoloCalendar($0) }.map(\.calendarIdentifier))
    }

    private func fetchItems(from start: Date, to end: Date, store: EKEventStore) async -> [ScheduleItem] {
        let calendars = selectedEKCalendars
        return await Task.detached(priority: .userInitiated) {
            let predicate = store.predicateForEvents(withStart: start, end: end, calendars: calendars)
            let events = store.events(matching: predicate)
            let items = events.map(ScheduleItem.init)
            return items.sorted { $0.startDate < $1.startDate }
        }.value
    }

    /// 活跃窗口缓存里某天的日程（视图常用入口，避免重复查询）
    nonisolated func cachedSchedules(onDay day: Date) -> [ScheduleItem] {
        // @Published 读取需在 MainActor；此处仅做值过滤，由调用侧（主线程视图）保证
        MainActor.assumeIsolated {
            let day = Calendar.current.startOfDay(for: day)
            let next = Calendar.current.date(byAdding: .day, value: 1, to: day) ?? day
            return schedules.filter { item in
                item.startDate < next && item.endDate > day
            }.sorted { $0.startDate < $1.startDate }
        }
    }

    // MARK: - 变更监听（无差别广播 → 防抖）

    private func startObservingChanges() {
        guard changeObserver == nil else { return }
        changeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: nil, queue: .main
        ) { [weak self] _ in
            let owner = self
            Task { @MainActor in
                owner?.scheduleReload()
            }
        }
    }

    private func stopObservingChanges() {
        if let changeObserver {
            NotificationCenter.default.removeObserver(changeObserver)
            self.changeObserver = nil
        }
        debounceTask?.cancel()
        debounceTask = nil
    }

    private func scheduleReload() {
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.changeDebounceInterval * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.handleStoreChanged()
        }
    }

    private func handleStoreChanged() async {
        guard isEnabled, authorizationStatus == .fullAccess else { return }
        refreshCalendars()
        await reloadActiveWindow()
    }

    // MARK: - 完成态（单场实例粒度，JSON 文件本地存储）

    /// 完成记录（量级小：一天数条，全量内存过滤足够；避免入 CoreData 触发 CloudKit schema 追加部署）
    private struct CompletionRecord: Codable {
        var externalId: String
        var occurrenceDay: Date
        var completedAt: Date
    }

    private var completionRecords: [CompletionRecord] = []
    private var completionsNeedLoad = true

    private var completionsFileURL: URL {
        URL.documentsDirectory.appendingPathComponent("schedule-completions.json")
    }

    /// 启动时调用或首次使用时惰性加载
    func loadCompletions() {
        guard completionsNeedLoad else { return }
        completionsNeedLoad = false
        guard let data = try? Data(contentsOf: completionsFileURL),
              let records = try? JSONDecoder().decode([CompletionRecord].self, from: data) else {
            completionRecords = []
            return
        }
        completionRecords = records
        rebuildCompletedDays()
    }

    private func rebuildCompletedDays() {
        var result: [String: Set<Date>] = [:]
        for record in completionRecords {
            result[record.externalId, default: []].insert(record.occurrenceDay)
        }
        completedDays = result
    }

    /// 持久化完成记录；失败返回 false 由调用方如实反馈（D01），不再静默吞错
    @discardableResult
    private func persistCompletions() -> Bool {
        guard let data = try? JSONEncoder().encode(completionRecords) else { return false }
        do {
            try data.write(to: completionsFileURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    func isCompleted(_ item: ScheduleItem) -> Bool {
        loadCompletionsIfNeeded()
        return completedDays[item.completionKey]?.contains(item.occurrenceDay) ?? false
    }

    /// 勾/取消一场日程的完成态（仅 Holo 本地，不写系统日历）
    /// - Returns: 持久化是否成功（D01：写盘失败时内存状态回滚，调用方如实提示，
    ///   不能让用户以为勾上了重启却弹回）
    @discardableResult
    func setCompleted(_ item: ScheduleItem, _ completed: Bool) -> Bool {
        loadCompletionsIfNeeded()
        let key = item.completionKey
        if completed {
            guard !(completedDays[key]?.contains(item.occurrenceDay) ?? false) else { return true }
        }
        let previousRecords = completionRecords
        if completed {
            completionRecords.append(
                CompletionRecord(externalId: key, occurrenceDay: item.occurrenceDay, completedAt: Date())
            )
        } else {
            completionRecords.removeAll {
                $0.externalId == key && $0.occurrenceDay == item.occurrenceDay
            }
        }
        guard persistCompletions() else {
            // 写盘失败：回滚内存变更，保持与磁盘一致
            completionRecords = previousRecords
            rebuildCompletedDays()
            return false
        }
        rebuildCompletedDays()
        return true
    }

    private func loadCompletionsIfNeeded() {
        if completionsNeedLoad { loadCompletions() }
    }
}

// MARK: - 日历信息（设置页勾选清单用）

struct ScheduleCalendarInfo: Identifiable, Equatable {
    let id: String
    let title: String
    let color: Color
    let isSubscribed: Bool
    /// Holo 专属日历（任务同步写入目标），分组置顶展示
    let isHolo: Bool
    /// 所属账户名（iCloud / Outlook 等），选择页分组用
    let sourceTitle: String
    let isSelected: Bool

    static func == (lhs: ScheduleCalendarInfo, rhs: ScheduleCalendarInfo) -> Bool {
        lhs.id == rhs.id && lhs.isSelected == rhs.isSelected
    }
}
