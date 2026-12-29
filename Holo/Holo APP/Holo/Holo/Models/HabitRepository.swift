//
//  HabitRepository.swift
//  Holo
//
//  习惯功能数据仓库
//  所有 Core Data 操作均在主线程 viewContext 执行，避免跨线程访问
//

import Foundation
import CoreData
import Combine
import os.log

// MARK: - 通知名称

nonisolated extension Notification.Name {
    /// 习惯数据变更通知（新增/编辑/删除习惯或记录时发送）
    static let habitDataDidChange = Notification.Name("habitDataDidChange")

    /// 打卡埋点事件总线（2026-10-19 产品埋点）：本文件同时被主 App 与 HoloWidgets
    /// 两个 target 编译，仓库层不能直接引用 App 侧的 HoloProductAnalytics（小组件
    /// target 编不过）；打卡事件经通知解耦，由主 App 侧埋点服务监听记录。
    static let holoHabitCheckinDidRecord = Notification.Name("holo.habit.checkinDidRecord")
    /// 新建习惯埋点事件总线（2026-10-25 字典 v2），同上解耦口径；userInfo["type"]=checkIn/numeric
    static let holoHabitDidCreate = Notification.Name("holo.habit.didCreate")
}

// MARK: - HabitRepository

/// 习惯功能数据仓库
/// 使用 @MainActor 保证所有操作在主线程执行
@MainActor
class HabitRepository: ObservableObject {

    let logger = Logger(subsystem: "com.holo.app", category: "HabitRepository")

    // MARK: - Singleton

    static let shared = HabitRepository()
    
    // MARK: - Published Properties
    
    /// 当前活跃（未归档）的习惯列表
    @Published var activeHabits: [Habit] = []
    /// 暂停中的习惯（未归档；供习惯墙折叠区展示）
    @Published private(set) var pausedHabits: [Habit] = []
    @Published private(set) var isReady: Bool = false
    
    // MARK: - Properties

    /// 主上下文（延迟初始化，避免进入模块前就阻塞主线程）
    lazy var context: NSManagedObjectContext = CoreDataStack.shared.viewContext

    /// 是否监听共享库远程变更（仅主 App 进程为 true）
    private let observesRemoteChanges: Bool

    /// 就绪门判定覆写（仅供单测注入；nil = 生产默认判定）
    private let readinessGateOverride: (() -> Bool)?

    // MARK: - Initialization

    private init() {
        observesRemoteChanges = true
        readinessGateOverride = nil
    }

    /// 注入自定义 context（测试用 in-memory；生产仍走 shared 单例）
    /// 与 Finance/Todo/Thought 等其他 Repository 保持一致的注入入口，
    /// 用于在不污染单例的前提下跑隔离测试。
    /// observesRemoteChanges 传 false 供小组件扩展进程使用：远程变更判定需要
    /// 比对主 App 共享 viewContext，而触碰它会在扩展进程内把 App 容器建出来。
    /// readinessGateOverride 仅供就绪门单测注入；生产实例一律走默认判定。
    init(context: NSManagedObjectContext, observesRemoteChanges: Bool = true,
         readinessGateOverride: (() -> Bool)? = nil) {
        // lazy 属性须在全部存储属性初始化后再赋值，顺序不能颠倒
        self.observesRemoteChanges = observesRemoteChanges
        self.readinessGateOverride = readinessGateOverride
        self.context = context
    }

    /// 就绪门：共享 store 未装载完成期间，对 viewContext 的任何 fetch 都会同步
    /// 等待装载队列、阻塞调用线程（2026-09-17 三方锁与 2026-10-06 模块黑屏同源）。
    /// 生产语义下只有「用共享主上下文 + store 未就绪」的实例需要推迟；
    /// 注入独立 context 的测试实例天然旁路，共享 store 装载完成后恒放行。
    func shouldDeferSetup() -> Bool {
        if let readinessGateOverride { return readinessGateOverride() }
        return context === CoreDataStack.shared.viewContext && !CoreDataStack.shared.isReady
    }

    /// Repository 的资源都由 ARC/Core Data 自行释放，无需切回主执行器做析构。
    /// 显式使用 nonisolated 可避开旧系统兼容析构 thunk 在 XCTest 宿主中的重复释放崩溃。
    nonisolated deinit {}

    func setup() {
        guard !isReady else { return }
        // 就绪门：store 未装载完成时推迟（绝不在此阻塞调用线程），
        // 排队等就绪后补跑并广播，拦截期间已上屏的空列表视图自动拿到数据。
        // 18 处「用到才初始化」调用点全部经此漏斗，一处设卡全量受护。
        if shouldDeferSetup() {
            scheduleDeferredSetup()
            return
        }
        performSetupNow()
    }

    /// 就绪门放行后的实际初始化（不走门，供排队补跑复用；
    /// store 加载失败终态下照常执行——fetch 进 catch 落空列表，不构成循环）
    private func performSetupNow() {
        _ = context
        registerRemoteChangeRefreshIfNeeded()
        performLoadActiveHabits()
        isReady = true
    }

    /// 就绪门排队（幂等）：挂起协程等 store 装载终态（成功或失败均会返回），
    /// 完成后补跑 setup 并广播一次。绝不阻塞任何线程。
    private var deferredSetupInFlight = false

    private func scheduleDeferredSetup() {
        guard !deferredSetupInFlight else { return }
        deferredSetupInFlight = true
        Task { [weak self] in
            await CoreDataStack.shared.waitUntilReady()
            guard let self else { return }
            self.deferredSetupInFlight = false
            guard !self.isReady else { return }
            self.performSetupNow()
            NotificationCenter.default.post(name: .habitDataDidChange, object: nil)
        }
    }

    // MARK: - iCloud 远程变更刷新

    /// 新设备上 CloudKit 后台导入晚于首次加载：habitDataDidChange 只在本地写入时发，
    /// 不监听远程变更会让习惯列表停在空态（iPad 首装习惯不显示的根因）。
    /// 远程变更防抖后重拉列表，并广播 habitDataDidChange 让视图层同步刷新。
    private var remoteChangeObserver: NSObjectProtocol?
    private var remoteChangeDebounce: Task<Void, Never>?

    private func registerRemoteChangeRefreshIfNeeded() {
        // 测试注入的独立 context 不挂共享 coordinator，避免污染测试进程；
        // 小组件进程（observesRemoteChanges=false）同理，且不得触碰共享 viewContext
        guard observesRemoteChanges,
              remoteChangeObserver == nil,
              context === CoreDataStack.shared.viewContext else { return }
        remoteChangeObserver = NotificationCenter.default.addObserver(
            forName: .NSPersistentStoreRemoteChange,
            object: CoreDataStack.shared.persistentContainer.persistentStoreCoordinator,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.scheduleRemoteChangeRefresh()
            }
        }
    }

    private func scheduleRemoteChangeRefresh() {
        remoteChangeDebounce?.cancel()
        remoteChangeDebounce = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            loadActiveHabits()
            NotificationCenter.default.post(name: .habitDataDidChange, object: nil)
        }
    }

    // MARK: - 数据加载

    /// 加载活跃习惯列表（暂停中的不进 activeHabits：看板/通知/小组件/AI 上下文都从这里取数，暂停即全链路安静）
    /// 外部直呼入口（GoalRepository/看板/GoalWorkshop/AI 数据源）同样过就绪门：
    /// store 未装载时排队随 deferred setup 补跑，绝不阻塞调用线程。
    func loadActiveHabits() {
        if shouldDeferSetup() {
            scheduleDeferredSetup()
            return
        }
        performLoadActiveHabits()
    }

    /// 就绪门放行后的实际加载（旧实现这里的 `if !isReady { _ = context }` 是
    /// 「触碰 viewContext 阻塞等装载」的等待 hack，正是本门要消灭的阻塞点）
    private func performLoadActiveHabits() {
        autoResumeExpiredPausesIfNeeded()
        HabitPauseWindowRepair.repairIfNeeded(context: context)
        let request = Habit.fetchRequest()
        request.predicate = NSPredicate(format: "isArchived == NO AND deletedAt == nil And isPaused == NO")
        request.sortDescriptors = [NSSortDescriptor(key: "sortOrder", ascending: true)]

        do {
            activeHabits = Self.deduplicatingCopies(try context.fetch(request))

            let pausedRequest = Habit.fetchRequest()
            pausedRequest.predicate = NSPredicate(format: "isArchived == NO And deletedAt == nil And isPaused == YES")
            pausedRequest.sortDescriptors = [NSSortDescriptor(key: "sortOrder", ascending: true)]
            pausedHabits = Self.deduplicatingCopies(try context.fetch(pausedRequest))
        } catch {
            logger.error("加载习惯失败: \(error)")
            activeHabits = []
            pausedHabits = []
        }
    }

    /// 到期的定时暂停自动恢复（打开 App / 数据刷新时懒检查，每天最多跑一次）。
    /// 关窗统一记到昨天：用户没打开 App 的日子没见过习惯回来，不该算断。
    private var lastAutoResumeCheckDay: Date?

    private func autoResumeExpiredPausesIfNeeded() {
        let calendar = HabitDayClock.calendar
        let today = calendar.startOfDay(for: Date())
        if let last = lastAutoResumeCheckDay, last == today { return }
        lastAutoResumeCheckDay = today

        let request = Habit.fetchRequest()
        request.predicate = NSPredicate(format: "isPaused == YES And isArchived == NO And deletedAt == nil")
        let paused = (try? context.fetch(request)) ?? []
        for habit in paused {
            guard let until = habit.pausedUntil else { continue }
            if calendar.startOfDay(for: until) <= habit.currentDay(calendar: calendar) {
                do {
                    // 恢复日当天也冻结：自动恢复是静默的，用户可能不知道习惯已回来
                    // （出境深夜到点恢复实锤），恢复日漏卡不该断。手动恢复不冻结。
                    try resumeHabit(habit, freezesResumeDay: true)
                } catch {
                    logger.error("自动恢复暂停习惯失败: \(error)")
                }
            }
        }
    }

    /// 同 id 副本只保留物理行号最小的一行（迁移事故的云端全量副本行号更大），
    /// 保持 fetch 的 sortOrder 排序。磁贴墙等列表以习惯 id 为身份键，
    /// 重复 id 会让 SwiftUI 渲染错乱（磁贴丢失/错位）；修复器合并完成前读路径必须先免疫。
    static func deduplicatingCopies(_ rows: [Habit]) -> [Habit] {
        deduplicatingRows(rows)
    }

    /// 上式的泛型版本，供打卡记录（HabitRecord）等同 id 重复会双计/错乱的子行使用。
    /// 本文件编译进小组件 target，算法自带实现，不引用主 App target 的 DuplicateRowFilter。
    static func deduplicatingRows<T: NSManagedObject>(_ rows: [T]) -> [T] {
        guard rows.count > 1 else { return rows }
        var survivorById: [UUID: T] = [:]
        for row in rows {
            guard let id = row.value(forKey: "id") as? UUID else { continue }
            if let existing = survivorById[id] {
                if physicalRowNumber(row) < physicalRowNumber(existing) {
                    survivorById[id] = row
                }
            } else {
                survivorById[id] = row
            }
        }
        guard survivorById.count != rows.count else { return rows }
        return rows.filter { row in
            guard let id = row.value(forKey: "id") as? UUID else { return true }
            return survivorById[id] === row
        }
    }

    /// 物理行号取自 objectID（即 SQLite Z_PK，落库后跨启动稳定）
    private static func physicalRowNumber(_ row: NSManagedObject) -> Int {
        Int(row.objectID.uriRepresentation().lastPathComponent) ?? Int.max
    }
    
    // MARK: - Habit CRUD

    /// 根据 ID 查找习惯（目标数据源等跨模块引用用）
    func findHabit(by id: UUID) -> Habit? {
        // 就绪门：深链/推送冷启动直达详情会在装载完成前走到这里，
        // 宁可短暂返回 nil（弹层兜底文案，deferred setup 广播后视图刷新自愈）
        // 也不在主线程同步等装载队列。
        if shouldDeferSetup() {
            scheduleDeferredSetup()
            return nil
        }
        let request = Habit.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@ AND deletedAt == nil", id as CVarArg)
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }

    /// 创建新习惯
    /// - Parameters:
    ///   - name: 习惯名称
    ///   - icon: SF Symbol 图标名
    ///   - color: Hex 颜色值
    ///   - type: 习惯类型
    ///   - frequency: 频率
    ///   - targetCount: 目标次数（打卡型）
    ///   - targetValue: 目标数值（数值型）
    ///   - unit: 单位（数值型）
    ///   - aggregationType: 聚合类型（数值型）
    ///   - reminderMode: 打卡提醒模式（仅打卡型参与提醒，默认跟随兜底）
    ///   - reminderTime: 单独提醒时间（solo 模式使用，默认 09:00）
    ///   - dayEndTime: 每日结算时间（默认 0:00 = 自然日）
    /// - Returns: 新建的习惯
    @discardableResult
    func createHabit(
        name: String,
        icon: String,
        color: String,
        type: HabitType,
        frequency: HabitFrequency = .daily,
        targetCount: Int? = nil,
        targetValue: Double? = nil,
        unit: String? = nil,
        habitDescription: String? = nil,
        aggregationType: HabitAggregationType = .sum,
        isBadHabit: Bool = false,
        reminderMode: HabitReminderMode = .follow,
        reminderTime: (hour: Int, minute: Int) = (hour: 9, minute: 0),
        dayEndTime: (hour: Int, minute: Int) = (hour: 0, minute: 0),
        folderID: UUID? = nil,
        prefersQuantityInput: Bool? = nil
    ) throws -> Habit {
        if !isReady { setup() }
        // 计算新的排序顺序
        try validateHabitFolder(folderID)
        let maxSortOrder = activeHabits.map { $0.sortOrder }.max() ?? -1

        let habit = Habit.create(
            in: context,
            name: name,
            icon: icon,
            color: color,
            type: type,
            frequency: frequency,
            targetCount: targetCount,
            targetValue: targetValue,
            unit: unit,
            habitDescription: habitDescription,
            aggregationType: aggregationType,
            isBadHabit: isBadHabit,
            sortOrder: maxSortOrder + 1,
            reminderMode: reminderMode,
            reminderTime: reminderTime,
            dayEndTime: dayEndTime
        )
        
        habit.folderID = folderID
        habit.prefersQuantityInput = prefersQuantityInput.map { NSNumber(value: $0) }
        do { try context.save() }
        catch { context.delete(habit); throw error }
        loadActiveHabits()
        // 新建习惯需出现在今日看板；看板白名单非空时自动纳入（不限频率），避免新建后看不到
        HabitStatsDisplaySettings.shared.addDashboardHabitIfNeeded(habit.id)
        notifyDataChange(habitId: habit.id)
        // 产品埋点：新建习惯经通知总线送达主 App 侧（同打卡事件，双 target 共享文件不能直调）
        NotificationCenter.default.post(
            name: .holoHabitDidCreate,
            object: nil,
            userInfo: ["type": type == .checkIn ? "checkIn" : "numeric"]
        )

        return habit
    }
    
    /// 更新习惯
    func updateHabit(_ habit: Habit, updates: HabitUpdates) throws {
        if !isReady { setup() }
        if let unit = updates.unit { try validateStorageUnitChange(for: habit, to: unit) }
        if let type = updates.type, type.rawValue != habit.type {
            habit.cumulativeStartDay = nil
            habit.type = type.rawValue
            bridgeRecordsForTypeChange(habit, to: type)
        }
        if let name = updates.name { habit.name = name }
        if let icon = updates.icon { habit.icon = icon }
        if let color = updates.color { habit.color = color }
        if let frequency = updates.frequency { habit.frequency = frequency.rawValue }
        if let targetCount = updates.targetCount { habit.targetCount = NSNumber(value: targetCount) }
        if let targetValue = updates.targetValue { habit.targetValue = NSNumber(value: targetValue) }
        if let unit = updates.unit { habit.unit = unit }
        if let aggregationType = updates.aggregationType {
            habit.habitAggregationType = aggregationType
            habit.cumulativeStartDay = nil
        }
        if let isBadHabit = updates.isBadHabit { habit.isBadHabit = isBadHabit }
        if let reminderMode = updates.reminderMode { habit.habitReminderMode = reminderMode }
        if let reminderTime = updates.reminderTime { habit.reminderTime = reminderTime }
        if let dayEndTime = updates.dayEndTime { habit.dayEndTime = dayEndTime }
        
        habit.updatedAt = Date()
        
        try context.save()
        loadActiveHabits()
        notifyDataChange(habitId: habit.id)
    }

    /// 类型切换架桥：把既有记录原地补齐新类型所需字段（幂等，可来回切）
    /// - 数值→打卡：有数值的记录补 isCompleted = true（数值保留）
    /// - 打卡→数值：已完成的记录补 value = 1（勾选语义保留为每次计 1）
    /// - 两个方向都清理「未完成且无数值」的空记录（勾了又取消/同步残留，无任何数据）
    /// 只改内存对象不落库，由调用方与类型写入同一事务一次 save
    func bridgeRecordsForTypeChange(_ habit: Habit, to newType: HabitType) {
        for record in getAllRecords(for: habit) {
            let hasValue = record.value != nil
            if !record.isCompleted && !hasValue {
                context.delete(record)
                continue
            }
            switch newType {
            case .checkIn:
                if hasValue { record.isCompleted = true }
            case .numeric:
                if record.isCompleted && !hasValue { record.value = NSNumber(value: 1) }
            }
        }
    }

    /// 归档习惯（软删除）
    func archiveHabit(_ habit: Habit) throws {
        if !isReady { setup() }
        habit.isArchived = true
        habit.updatedAt = Date()
        
        try context.save()
        loadActiveHabits()
        notifyDataChange(habitId: habit.id)
    }
    
    /// 恢复归档的习惯
    func unarchiveHabit(_ habit: Habit) throws {
        if !isReady { setup() }
        habit.isArchived = false
        habit.updatedAt = Date()

        try context.save()
        loadActiveHabits()
        notifyDataChange(habitId: habit.id)
    }

    // MARK: - 暂停 / 恢复（连续天数冻结）

    /// 暂停习惯：从今天起退出今日清单/看板/通知/小组件，连续进度冻结保留
    /// - Parameter until: 计划恢复日（当天重新出现）；nil = 无限期，手动恢复
    func pauseHabit(_ habit: Habit, until: Date? = nil) throws {
        if !isReady { setup() }
        guard !habit.isPaused else { return }

        let calendar = HabitDayClock.calendar
        habit.isPaused = true
        habit.pausedUntil = until.map { calendar.startOfDay(for: $0) }
        var windows = habit.pauseWindows
        windows.append(HabitPauseWindow(
            startDate: habit.currentDay(calendar: calendar),
            endDate: nil
        ))
        habit.pauseWindows = windows
        habit.updatedAt = Date()

        try context.save()
        loadActiveHabits()
        notifyDataChange(habitId: habit.id)
    }

    /// 恢复暂停的习惯：窗口关到昨天（今天即回到今日清单），连续天数从冻结处接续
    /// - Parameter freezesResumeDay: 静默的定时恢复传 true，恢复日当天一并冻结
    ///   （用户可能不知道习惯已回来）；手动恢复传默认 false，当天照常站岗
    func resumeHabit(_ habit: Habit, freezesResumeDay: Bool = false) throws {
        if !isReady { setup() }
        guard habit.isPaused else { return }

        let calendar = HabitDayClock.calendar
        let today = habit.currentDay(calendar: calendar)

        habit.isPaused = false
        habit.pausedUntil = nil
        var windows = habit.pauseWindows
        if let index = windows.lastIndex(where: { $0.endDate == nil }) {
            let startDay = calendar.startOfDay(for: windows[index].startDate)
            if startDay >= today {
                // 当天暂停当天恢复：没有冻结任何一天，窗口无效不落库
                windows.remove(at: index)
            } else {
                windows[index].endDate = freezesResumeDay
                    ? today
                    : calendar.date(byAdding: .day, value: -1, to: today)
            }
        }
        habit.pauseWindows = windows
        habit.updatedAt = Date()

        try context.save()
        loadActiveHabits()
        notifyDataChange(habitId: habit.id)
    }

    /// 通过 ID 恢复暂停的习惯（安全方法，用于习惯墙折叠区行内按钮）
    func resumeHabitById(_ habitId: UUID) throws {
        if !isReady { setup() }
        let request = Habit.fetchRequest()
        // 回收站里的习惯不改状态（恢复后要和删除前一致），按编号也取不到它
        request.predicate = NSPredicate(format: "id == %@ AND deletedAt == nil", habitId as CVarArg)
        request.fetchLimit = 1

        guard let habit = try context.fetch(request).first else {
            return  // 习惯不存在，或已在回收站
        }

        try resumeHabit(habit)
    }

    /// 统计某日期区间内被冻结的天数（完成率等分母从这里挖掉暂停期）
    func pausedDayCount(for habit: Habit, in range: ClosedRange<Date>) -> Int {
        let calendar = Calendar.current
        var count = 0
        var day = calendar.startOfDay(for: range.lowerBound)
        let lastDay = calendar.startOfDay(for: range.upperBound)
        while day <= lastDay {
            if habit.isDayPaused(day) { count += 1 }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return count
    }

    /// 删除习惯：进回收站（东林 2026-12-23 拍板「删除要进回收站，自带状态的进度不能直接丢」）。
    /// 习惯本体与全部有效打卡记录打上同一批次号软删——记录随本体一起从所有读入口消失、
    /// 一起恢复，30 天到期后由回收站一并物理清理。暂停状态、排序、文件夹归属原样保留。
    /// 提醒不在这里单独取消：滚动调度器监听 habitDataDidChange 重排，数据源 getActiveHabits()
    /// 已不含软删习惯（与归档 / 暂停同一机制）。
    func deleteHabit(_ habit: Habit) throws {
        if !isReady { setup() }
        guard habit.deletedAt == nil else { return }
        let habitId = habit.id
        let group = try Self.softDeleteGroup(for: habit, in: context)
        let batch = RecycleBinBatch.softDeleting(
            group,
            modules: [RecycleBinBatch.ModuleCode.habit],
            summary: String(localized: "删除习惯 · \(habit.name.holoRecycleBinItemTitle)"),
            in: context
        )

        do {
            try context.save()
        } catch {
            // 保存失败只还原本次的标记，不 rollback 共享 context（会抹掉其他模块待保存数据）
            for object in group { object.clearDeletedMark() }
            context.delete(batch)
            throw error
        }
        loadActiveHabits()
        notifyDataChange(habitId: habitId)
        NotificationCenter.default.post(
            name: Notification.Name("HoloAILifeDataSourceInvalidated"),
            object: nil,
            userInfo: ["sourceID": habitId.uuidString]
        )
    }

    /// 一次删除事件里随习惯本体一起进回收站的对象：本体 + 全部有效打卡记录。
    /// 记录按 habitId 取（导入与旧记录可能没建关系）；已在回收站的记录保持原批次不动。
    /// GoalRepository 连带删除目标创建的习惯时复用，口径只有这一处。
    nonisolated static func softDeleteGroup(for habit: Habit, in context: NSManagedObjectContext) throws -> [SoftDeletable] {
        let request = NSFetchRequest<HabitRecord>(entityName: "HabitRecord")
        request.predicate = NSPredicate(format: "habitId == %@ AND deletedAt == nil", habit.id as CVarArg)
        return [habit] + (try context.fetch(request))
    }

    /// 通过 ID 删除习惯（安全方法，用于视图 dismiss 后的延迟删除）；同样进回收站
    func deleteHabitById(_ habitId: UUID) throws {
        if !isReady { setup() }
        let request = Habit.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@ AND deletedAt == nil", habitId as CVarArg)
        request.fetchLimit = 1

        guard let habit = try context.fetch(request).first else {
            return  // 习惯不存在，可能已被删除
        }

        try deleteHabit(habit)
    }
    
    /// 通过 ID 归档习惯（安全方法，用于视图 dismiss 后的延迟归档）
    func archiveHabitById(_ habitId: UUID) throws {
        if !isReady { setup() }
        let request = Habit.fetchRequest()
        // 回收站里的习惯不改状态（恢复后要和删除前一致），按编号也取不到它
        request.predicate = NSPredicate(format: "id == %@ AND deletedAt == nil", habitId as CVarArg)
        request.fetchLimit = 1

        guard let habit = try context.fetch(request).first else {
            return  // 习惯不存在，或已在回收站
        }

        habit.isArchived = true
        habit.updatedAt = Date()
        
        try context.save()
        loadActiveHabits()
        notifyDataChange(habitId: habitId)
    }
    
    /// 更新习惯排序
    func updateHabitOrder(_ habits: [Habit]) throws {
        if !isReady { setup() }
        for (index, habit) in habits.enumerated() {
            habit.sortOrder = Int16(index)
        }

        try context.save()
        loadActiveHabits()
        // 顺序是跨模块事实（看板/今天页/小组件同源），落库后广播刷新
        notifyDataChange()
    }
    
    // MARK: - Record Operations

    func validateHabitFolder(_ id: UUID?) throws {
        guard let id else { return }
        let request = NSFetchRequest<HabitFolder>(entityName: "HabitFolder")
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        guard try context.count(for: request) > 0 else { throw HabitError.notFound }
    }

    func hasRecordedMeasurement(for habit: Habit) -> Bool {
        guard habit.isNumericType, habit.configuredAggregationType == .latest else { return false }
        return getAllRecords(for: habit).contains { $0.valueDouble?.isFinite == true }
    }

    func validateStorageUnitChange(for habit: Habit, to unit: String?) throws {
        let implicitUnit = habit.isCountType ? String(localized: "次") : nil
        let oldUnit = HoloQuantityUnit.label(habit.unit) ?? implicitUnit
        let newUnit = HoloQuantityUnit.label(unit) ?? implicitUnit
        guard !HoloQuantityUnit.sameStorageUnit(oldUnit, newUnit) else { return }
        // 回收站中的原值也可能恢复，所以同一序列需要沿用原口径。
        let request = HabitRecord.fetchRequest()
        request.predicate = NSPredicate(format: "habitId == %@ AND value != nil", habit.id as CVarArg)
        request.fetchLimit = 1
        guard try context.count(for: request) == 0 else { throw HabitError.unitChangeRequiresNewSeries }
    }
    
    /// 打卡（打卡型习惯）- 切换今日完成状态
    /// - Parameters:
    ///   - habit: 习惯
    ///   - note: 本次打卡备注（取消打卡时忽略；AI/手动补备注传入）
    ///   - analyticsSource: 埋点来源标识（manual=手动 UI，ai=AI 对话记打卡）
    /// - Returns: 当前完成状态
    @discardableResult
    func toggleCheckIn(for habit: Habit, note: String? = nil, analyticsSource: String = "manual") throws -> Bool {
        if !isReady { setup() }
        guard habit.isCheckInType else { return false }
        // 回收站里的习惯不再接新记录（旧硬删时代对象已销毁，软删后对象仍在，需显式挡住）
        guard habit.deletedAt == nil else { return false }
        // 暂停期不打卡（详情页/磁贴/AI 工具/小组件共用此闸）；想打卡先恢复
        guard !habit.isPaused else { return false }

        // 查找今日记录
        if let existingRecord = findTodayCheckInRecord(for: habit) {
            // 切换完成状态（取消打卡保留原备注）
            let oldCompleted = existingRecord.isCompleted, oldNote = existingRecord.note, oldDate = existingRecord.date
            existingRecord.isCompleted.toggle()
            if existingRecord.isCompleted {
                if !existingRecord.isRetroactive && existingRecord.date > Date() {
                    existingRecord.date = Date()
                }
                if let note, !note.isEmpty {
                    existingRecord.note = note
                }
            }
            do { try context.save() }
            catch {
                existingRecord.isCompleted = oldCompleted
                existingRecord.note = oldNote
                existingRecord.date = oldDate
                throw error
            }
            notifyDataChange(habitId: habit.id)
            // 产品埋点：仅成功打卡记事件（撤销打卡不打），经通知总线送达主 App 侧
            if existingRecord.isCompleted {
                NotificationCenter.default.post(
                    name: .holoHabitCheckinDidRecord,
                    object: nil,
                    userInfo: ["kind": "check", "source": analyticsSource]
                )
            }
            return existingRecord.isCompleted
        } else {
            try insertTodayCompletedCheckIn(for: habit, note: note, analyticsSource: analyticsSource)
            return true
        }
    }

    /// 打卡（打卡型习惯）- 确保「今日已完成」，不翻转
    ///
    /// AI 对话通道专用：用户说「吃了维生素」表达的是「已完成」，重复说一遍不能变成取消；
    /// 取消走 cancel_check_in 等独立动作。手动点击磁贴仍走 `toggleCheckIn`。
    /// - Returns: `true` 本次新增完成；`false` 今日原本已完成（库内无变化）；`nil` 该习惯当前不可打卡（非打卡型 / 已删除 / 暂停中）
    func setCheckInCompleted(for habit: Habit, note: String? = nil, analyticsSource: String = "manual") throws -> Bool? {
        if !isReady { setup() }
        guard habit.isCheckInType, habit.deletedAt == nil, !habit.isPaused else { return nil }
        if let existingRecord = findTodayCheckInRecord(for: habit) {
            guard !existingRecord.isCompleted else { return false }
            let oldCompleted = existingRecord.isCompleted, oldNote = existingRecord.note, oldDate = existingRecord.date
            existingRecord.isCompleted = true
            if !existingRecord.isRetroactive, existingRecord.date > Date() {
                existingRecord.date = Date()
            }
            if let note, !note.isEmpty {
                existingRecord.note = note
            }
            do { try context.save() }
            catch {
                existingRecord.isCompleted = oldCompleted
                existingRecord.note = oldNote
                existingRecord.date = oldDate
                throw error
            }
            notifyDataChange(habitId: habit.id)
            NotificationCenter.default.post(
                name: .holoHabitCheckinDidRecord,
                object: nil,
                userInfo: ["kind": "check", "source": analyticsSource]
            )
            return true
        }
        try insertTodayCompletedCheckIn(for: habit, note: note, analyticsSource: analyticsSource)
        return true
    }

    /// 今日尚无记录时新建一条已完成记录（toggleCheckIn 与 setCheckInCompleted 共用）
    private func insertTodayCompletedCheckIn(for habit: Habit, note: String?, analyticsSource: String) throws {
        let inserted = HabitRecord.createCheckIn(in: context, habit: habit, isCompleted: true, note: note)
        do { try context.save() }
        catch { context.delete(inserted); throw error }
        notifyDataChange(habitId: habit.id)
        NotificationCenter.default.post(
            name: .holoHabitCheckinDidRecord,
            object: nil,
            userInfo: ["kind": "check", "source": analyticsSource]
        )
    }
    
    /// 添加数值记录（数值型习惯）
    /// - Parameters:
    ///   - habit: 习惯
    ///   - value: 数值
    ///   - note: 备注
    /// - Returns: 新建的记录
    @discardableResult
    func addNumericRecord(
        for habit: Habit, value: Double, note: String? = nil, analyticsSource: String = "manual", recordID: UUID? = nil
    ) throws -> HabitRecord {
        guard habit.deletedAt == nil else { throw HabitError.notFound }
        // 暂停期不记数，与打卡型同一道闸
        guard !habit.isPaused else { throw HabitError.habitIsPaused }
        if let recordID {
            let request = HabitRecord.fetchRequest()
            request.predicate = NSPredicate(format: "id == %@", recordID as CVarArg)
            request.fetchLimit = 1
            if let existing = try context.fetch(request).first {
                guard existing.habitId == habit.id, existing.deletedAt == nil, existing.valueDouble != nil else {
                    throw HabitError.invalidData
                }
                return existing
            }
        }
        let record = HabitRecord.createNumeric(in: context, habit: habit, value: value, note: note)
        if let recordID { record.id = recordID }

        do { try context.save() }
        catch { context.delete(record); throw error }
        notifyDataChange(habitId: habit.id)
        // 产品埋点：数值型记录一笔（incrementCount 快捷 +1 复用此函数，天然覆盖）
        NotificationCenter.default.post(
            name: .holoHabitCheckinDidRecord,
            object: nil,
            userInfo: ["kind": "numeric", "source": analyticsSource]
        )

        return record
    }

    /// 快捷 +1（计数类数值型习惯）
    @discardableResult
    func incrementCount(for habit: Habit, by amount: Int = 1, analyticsSource: String = "manual") throws -> HabitRecord {
        return try addNumericRecord(for: habit, value: Double(amount), analyticsSource: analyticsSource)
    }
    
    /// 删除记录
    func deleteRecord(_ record: HabitRecord) throws {
        try changePersistedRecord(record, delete: true)
    }

    /// 撤销今日最近一笔记录（数值型习惯误记 / 多 +1 时回退用）
    /// - 删除今日该习惯 date 最大的一条记录，今日进度统计随之自动重算
    /// - Returns: 是否成功删除（false = 今日无记录可删，不抛错）
    @discardableResult
    func removeLatestTodayRecord(for habit: Habit) throws -> Bool {
        try removeLatestTodayRecordValue(for: habit) != nil
    }

    func removeLatestTodayRecordValue(for habit: Habit) throws -> Double? {
        if !isReady { setup() }
        // 历史迁移或同步可能留下空值记录；撤销只针对最新一笔有效数值记录
        guard let latest = getTodayRecords(for: habit).first(where: { $0.valueDouble?.isFinite == true }),
              let value = latest.valueDouble else {
            return nil
        }
        try deleteRecord(latest)
        return value
    }
    
    /// 更新记录
    func updateRecord(_ record: HabitRecord, value: Double?, note: String?) throws {
        try changePersistedRecord(record, delete: false, value: value, note: note)
    }

    // MARK: - 补签（Retroactive Check-in）

    /// 补签写入结果
    enum RetroactiveCheckInResult {
        /// 成功（打卡型附带连续天数恢复前后的值，供 UI 反馈）
        case success(streakBefore: Int, streakAfter: Int)
        /// 目标日已有完成记录：幂等返回，不写入不扣额度
        case alreadyCompleted
        /// 日期不在可补窗口内（仅最近 7 天的过去日期）
        case invalidDate
        /// 免费额度已用完（UI 层接到此结果应走付费墙）
        case requiresPlus
    }

    /// 最近 7 天内可补签的日期（升序，元素为 startOfDay）
    /// - 打卡型：好习惯返回未打卡日（含周/月频率——真实做了忘记录同样可补）
    /// - 数值型：当天无任何记录的日子
    /// - 坏习惯不参与补签（「补做坏事」无意义）
    /// - 早于习惯创建日的日子不算漏卡
    func retroactiveEligibleDays(for habit: Habit) -> [Date] {
        guard retroactiveSupported(habit) else { return [] }

        let calendar = Calendar.current
        let today = habit.currentDay(calendar: calendar)
        let createdDay = habit.creationDay(calendar: calendar)

        // 一次取回窗口内该习惯的全部记录，内存判定逐日是否可补
        guard let windowStart = calendar.date(byAdding: .day, value: -(HabitRetroactivePolicy.lookbackDays - 1), to: today),
              let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else {
            return []
        }
        let records = records(for: habit, from: windowStart, through: yesterday)

        var daysWithCompletion: Set<Date> = []   // 打卡型：该日有完成记录
        var daysWithAnyRecord: Set<Date> = []    // 数值型：该日有任何记录
        for record in records {
            let day = record.attributedDay(dayEndMinutes: habit.dayEndMinutes, calendar: calendar)
            if record.isCompleted { daysWithCompletion.insert(day) }
            daysWithAnyRecord.insert(day)
        }

        var eligible: [Date] = []
        for offset in stride(from: -(HabitRetroactivePolicy.lookbackDays - 1), through: -1, by: 1) {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            guard day >= createdDay else { continue }
            // 冻结日不叫漏卡
            if habit.isDayPaused(day, calendar: calendar) { continue }
            if habit.isCheckInType {
                if !daysWithCompletion.contains(day) { eligible.append(day) }
            } else {
                if !daysWithAnyRecord.contains(day) { eligible.append(day) }
            }
        }
        return eligible
    }

    /// 补签目标日是否落在可补窗口内（最近 7 天的过去日期；「今天」按习惯结算时间判定）
    func isRetroactiveWindowValid(_ day: Date, for habit: Habit) -> Bool {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: day)
        let today = habit.currentDay(calendar: calendar)
        guard dayStart < today else { return false }
        guard let earliest = calendar.date(byAdding: .day, value: -(HabitRetroactivePolicy.lookbackDays - 1), to: today) else {
            return false
        }
        return dayStart >= earliest
    }

    /// 预览补签后的连续天数：借助未保存的 pending 记录让既有 streak 算法「看到」补签效果，
    /// 算完立即删除，不留痕。仅打卡型有意义。
    func simulateStreakAfterRetroactiveCheckIn(for habit: Habit, on day: Date) -> (before: Int, after: Int) {
        guard habit.isCheckInType else { return (0, 0) }
        let before = calculateStreakInfo(for: habit).value

        let pending = HabitRecord.createRetroactiveCheckIn(in: context, habit: habit, on: day)
        let after = calculateStreakInfo(for: habit).value
        context.delete(pending)

        return (before, after)
    }

    /// 执行补签写入（额度校验、幂等、通知都在这）
    /// - Parameters:
    ///   - habit: 目标习惯
    ///   - day: 补签目标日（startOfDay）
    ///   - value: 数值型补签值（计数型默认 1；打卡型忽略）
    ///   - note: 备注（可选）
    ///   - allowsFullHistory: true = 补记模式，不限 7 天窗口（创建日 ~ 昨天任意一天）
    @discardableResult
    func retroactiveCheckIn(
        for habit: Habit,
        on day: Date,
        value: Double? = nil,
        note: String? = nil,
        allowsFullHistory: Bool = false
    ) throws -> RetroactiveCheckInResult {
        guard retroactiveSupported(habit) else { return .invalidDate }
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: day)
        // 早于习惯创建日的日期不可补（那时习惯还不存在）
        guard dayStart >= habit.creationDay(calendar: calendar) else { return .invalidDate }
        if allowsFullHistory {
            // 补记：只要早于今天即可（今天请直接打卡）
            guard dayStart < habit.currentDay(calendar: calendar) else { return .invalidDate }
        } else {
            guard isRetroactiveWindowValid(day, for: habit) else { return .invalidDate }
        }

        let dayRecords = records(for: habit, on: dayStart)

        // 幂等识别前移（2026-10 重构）：已完成日在配额门禁之前识别，
        // 给「这一天已经记录过了」，不展示无意义付费墙、不扣额度
        if habit.isCheckInType, dayRecords.contains(where: { $0.isCompleted }) {
            return .alreadyCompleted
        }

        // 额度：Plus 无限；免费用尽返回 requiresPlus，由 UI 层弹付费墙
        let isPlus = HoloEntitlementState.shared.isPlusActive
        if !isPlus, HabitRetroactiveQuota.remaining() <= 0 {
            return .requiresPlus
        }

        let streakBefore = calculateStreakInfo(for: habit).value

        if habit.isCheckInType {
            // 当天存在「取消态」记录（曾打卡又取消）时复用它，保持一天一条的数据形态。
            // 转为补签后 date 归到目标日零点：补签记录的归属不随结算时间平移，
            // 保留实时时刻会让它在下次读取时被平移到别的日子
            if let canceled = dayRecords.first {
                canceled.isCompleted = true
                canceled.isRetroactive = true
                canceled.date = dayStart
                if let note, !note.isEmpty { canceled.note = note }
            } else {
                _ = HabitRecord.createRetroactiveCheckIn(in: context, habit: habit, on: dayStart, note: note)
            }
        } else {
            // 数值型：计数类默认补 1 次；测量类必须带值
            let numericValue: Double
            let isCount = habit.isCountType(on: dayStart)
            if let value, value.isFinite, isCount ? value > 0 : value >= 0 {
                numericValue = value
            } else if value == nil, isCount, habit.prefersQuantityInput?.boolValue != true {
                numericValue = 1
            } else {
                return .invalidDate
            }
            _ = HabitRecord.createRetroactiveNumeric(in: context, habit: habit, on: dayStart, value: numericValue, note: note)
        }

        try context.save()
        if !isPlus { HabitRetroactiveQuota.consume() }
        notifyDataChange(habitId: habit.id)
        // 产品埋点：补签成功也是一次有效完成（kind=retroactive 与当日打卡区分开）
        NotificationCenter.default.post(
            name: .holoHabitCheckinDidRecord,
            object: nil,
            userInfo: ["kind": "retroactive", "source": "manual"]
        )

        let streakAfter = habit.isCheckInType ? calculateStreakInfo(for: habit).value : 0
        return .success(streakBefore: streakBefore, streakAfter: streakAfter)
    }

    /// 补签窗口内已被补录的日子（升序，元素为 startOfDay）
    func retroactiveDaysInWindow(for habit: Habit) -> [Date] {
        guard retroactiveSupported(habit) else { return [] }
        let calendar = Calendar.current
        return retroactiveWindowDays(for: habit, calendar: calendar).filter { retroactiveRecord(for: habit, on: $0) != nil }
    }

    /// 该日的补录记录（最近一条；没有则 nil）。归属日与补录写入同口径。
    func retroactiveRecord(for habit: Habit, on day: Date) -> HabitRecord? {
        let dayStart = Calendar.current.startOfDay(for: day)
        return records(for: habit, on: dayStart)
            .filter { $0.isRetroactive && $0.deletedAt == nil && (habit.isCheckInType ? $0.isCompleted : true) }
            .max { $0.createdAt < $1.createdAt }
    }

    /// 撤销一次补录：打卡型翻回未完成（与当日取消打卡同形态），数值型删除这条补录记录。
    /// - Returns: 是否撤销了记录（false = 该日没有可撤销的补录，不抛错）
    @discardableResult
    func undoRetroactiveCheckIn(for habit: Habit, on day: Date) throws -> Bool {
        guard let record = retroactiveRecord(for: habit, on: day) else { return false }
        let consumedAt = record.createdAt
        if habit.isCheckInType {
            record.isCompleted = false
            record.isRetroactive = false
            try context.save()
        } else {
            try deleteRecord(record)
        }
        // 额度与扣减同口径：Plus 无限，不退；免费用户退回补录当月的次数
        if !HoloEntitlementState.shared.isPlusActive {
            HabitRetroactiveQuota.refund(consumedAt: consumedAt)
        }
        notifyDataChange(habitId: habit.id)
        return true
    }

    /// 补签窗口内的全部日子（升序）：最近 N 天的过去日期，不早于习惯创建日
    private func retroactiveWindowDays(for habit: Habit, calendar: Calendar) -> [Date] {
        let today = habit.currentDay(calendar: calendar)
        let createdDay = habit.creationDay(calendar: calendar)
        return stride(from: -(HabitRetroactivePolicy.lookbackDays - 1), through: -1, by: 1).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: today), day >= createdDay else { return nil }
            return day
        }
    }

    /// 该习惯是否支持补签：打卡型/数值型的好习惯（坏习惯不参与）。
    /// 可补日列表、补签写入、窗口内已补录日三个入口共用这道闸——回收站里的习惯
    /// 不接新记录（旧硬删时代对象已销毁，软删后对象仍在，需显式挡住）。
    private func retroactiveSupported(_ habit: Habit) -> Bool {
        guard habit.deletedAt == nil, !habit.isBadHabit else { return false }
        return habit.isCheckInType || habit.isNumericType
    }
    
    // MARK: - Query Methods

    // MARK: 归属日查询（按习惯的每日结算时间，见 HabitDayAttribution）

    /// 归属到 [firstDay, lastDay] 这些日子的全部有效记录（按 date 倒序）。
    /// SQL 只能按真实 `date` 过滤：先按真实时间轴取超集，再按归属日精确过滤；
    /// 默认结算（0:00）时超集即精确集，不再二次过滤。
    func records(for habit: Habit, from firstDay: Date, through lastDay: Date) -> [HabitRecord] {
        (try? fetchRecords(for: habit, from: firstDay, through: lastDay)) ?? []
    }

    /// 需要明确区分读取失败与零记录的目标、来源明细共用此入口。
    func fetchRecords(for habit: Habit, from firstDay: Date, through lastDay: Date) throws -> [HabitRecord] {
        let calendar = Calendar.current
        let dayEnd = habit.dayEndMinutes
        let window = HabitDayAttribution.rawFetchWindow(
            firstDay: firstDay, lastDay: lastDay, dayEndMinutes: dayEnd, calendar: calendar
        )
        let request = HabitRecord.fetchRequest()
        request.predicate = NSPredicate(
            format: "habitId == %@ AND date >= %@ AND date < %@ AND deletedAt == nil",
            habit.id as CVarArg,
            window.start as NSDate,
            window.end as NSDate
        )
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
        let rows = Self.deduplicatingRows(try context.fetch(request))
        guard dayEnd != 0 else { return rows }

        let first = calendar.startOfDay(for: firstDay)
        let last = calendar.startOfDay(for: lastDay)
        return rows.filter { row in
            let day = row.attributedDay(dayEndMinutes: dayEnd, calendar: calendar)
            return day >= first && day <= last
        }
    }

    /// 归属到 day 的全部有效记录（按 date 倒序）
    func records(for habit: Habit, on day: Date) -> [HabitRecord] {
        records(for: habit, from: day, through: day)
    }

    /// 该习惯全部「已完成」记录的归属日集合（一次 fetch）。
    /// 主线程治理（2026-12-06）：连续天数倒查原先逐日 `hasCompletedRecord`，每天一次 Core Data
    /// fetch，连续 N 天就是 N 次；真机录制里记一笔习惯光重算连续天数就占主线程约 360ms。
    /// 口径与 `fetchRecords` 一致：同样的去重，实时记录按结算时间归属、整日坐标记录原样返回。
    func completedDaySet(for habit: Habit) -> Set<Date> {
        let calendar = Calendar.current
        let dayEnd = habit.dayEndMinutes
        var days = Set<Date>()
        for row in getRecords(for: habit, in: nil) where row.isCompleted {
            days.insert(dayEnd == 0
                ? calendar.startOfDay(for: row.date)
                : row.attributedDay(dayEndMinutes: dayEnd, calendar: calendar))
        }
        return days
    }

    /// day 是否有完成打卡（连续天数逐日倒查、补签幂等共用）
    func hasCompletedRecord(for habit: Habit, on day: Date) -> Bool {
        records(for: habit, on: day).contains { $0.isCompleted }
    }

    /// 「一个发现」依据跳转用：打卡记录 id → 所属习惯 id（只读；记录不存在/已删返回 nil）。
    func habitId(ofRecord recordID: UUID) -> UUID? {
        let request = NSFetchRequest<HabitRecord>(entityName: "HabitRecord")
        request.predicate = NSPredicate(format: "id == %@ AND deletedAt == nil", recordID as CVarArg)
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first?.habitId
    }

    /// 查找今日打卡记录（「今日」按习惯结算时间：结算前仍是前一天）
    func findTodayCheckInRecord(for habit: Habit) -> HabitRecord? {
        records(for: habit, on: habit.currentDay()).first
    }
    
    /// 获取今日所有记录（数值型习惯）
    func getTodayRecords(for habit: Habit) -> [HabitRecord] {
        records(for: habit, on: habit.currentDay())
    }

    /// 获取指定日期范围的记录。范围按习惯的日界坐标理解：实时记录以归属时刻
    /// （真实时刻减去结算时长）判定是否落在范围内，补签记录以目标日判定。
    func getRecords(for habit: Habit, in range: ClosedRange<Date>?) -> [HabitRecord] {
        let request = HabitRecord.fetchRequest()
        let dayEnd = habit.dayEndMinutes

        if let range = range {
            // 实时记录归属时刻 = 真实时刻 − 结算时长，真实 date 上界要相应外扩
            let rawUpper = range.upperBound.addingTimeInterval(TimeInterval(dayEnd) * 60)
            request.predicate = NSPredicate(
                format: "habitId == %@ AND date >= %@ AND date <= %@ AND deletedAt == nil",
                habit.id as CVarArg,
                range.lowerBound as NSDate,
                rawUpper as NSDate
            )
        } else {
            request.predicate = NSPredicate(format: "habitId == %@ AND deletedAt == nil", habit.id as CVarArg)
        }

        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]

        let rows = Self.deduplicatingRows((try? context.fetch(request)) ?? [])
        guard let range, dayEnd != 0 else { return rows }
        let calendar = Calendar.current
        return rows.filter { range.contains($0.attributedMoment(dayEndMinutes: dayEnd, calendar: calendar)) }
    }
    
    /// 获取所有记录（按时间倒序）
    func getAllRecords(for habit: Habit) -> [HabitRecord] {
        return getRecords(for: habit, in: nil)
    }

    // MARK: - 记录概况聚合（Agent discover 用）

    /// 单个习惯的记录概况：只含聚合值，不加载任何原始记录。
    struct RecordOverview: Sendable {
        let total: Int
        let earliest: Date?
        let latest: Date?
        let recent30: Int
    }

    /// 一次性算出每个习惯的记录概况（总数/最早/最晚/近30天条数）。
    /// 纯 SQL 聚合（@count/@min/@max group by habitId），后台 context 执行，
    /// 不占主线程也不把记录行拉进内存——Agent 跨域分析启动前的 discover
    /// 探查用（旧实现按习惯全量 getAllRecords 在主线程数 min/max，
    /// 重度用户记录多时会把主线程冻住）。
    nonisolated static func recordOverviews(now: Date = Date()) async -> [UUID: RecordOverview] {
        await CoreDataStack.shared.waitUntilReady()
        let context = CoreDataStack.shared.newBackgroundContext()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let thirtyDaysAgo = calendar.date(byAdding: .day, value: -29, to: today) ?? today
        return await context.perform {
            func fetchRows(predicate: NSPredicate) -> [[String: Any]] {
                let request = NSFetchRequest<NSDictionary>(entityName: "HabitRecord")
                request.resultType = .dictionaryResultType
                request.predicate = predicate

                let habitID = NSExpressionDescription()
                habitID.name = "habitId"
                habitID.expression = NSExpression(forKeyPath: "habitId")
                habitID.expressionResultType = .UUIDAttributeType

                let total = NSExpressionDescription()
                total.name = "total"
                total.expression = NSExpression(
                    forFunction: "count:",
                    arguments: [NSExpression(forKeyPath: "date")]
                )
                total.expressionResultType = .integer64AttributeType

                let earliest = NSExpressionDescription()
                earliest.name = "earliest"
                earliest.expression = NSExpression(
                    forFunction: "min:",
                    arguments: [NSExpression(forKeyPath: "date")]
                )
                earliest.expressionResultType = .dateAttributeType

                let latest = NSExpressionDescription()
                latest.name = "latest"
                latest.expression = NSExpression(
                    forFunction: "max:",
                    arguments: [NSExpression(forKeyPath: "date")]
                )
                latest.expressionResultType = .dateAttributeType

                request.propertiesToFetch = [habitID, total, earliest, latest]
                request.propertiesToGroupBy = [habitID]
                return ((try? context.fetch(request)) as? [[String: Any]]) ?? []
            }

            let allRows = fetchRows(predicate: NSPredicate(format: "deletedAt == nil"))
            let recentRows = fetchRows(predicate: NSPredicate(
                format: "deletedAt == nil AND date >= %@",
                thirtyDaysAgo as NSDate
            ))
            let recentByHabit = Dictionary(
                recentRows.compactMap { row -> (UUID, Int)? in
                    guard let id = row["habitId"] as? UUID,
                          let count = row["total"] as? Int else { return nil }
                    return (id, count)
                },
                uniquingKeysWith: { first, _ in first }
            )

            var overviews: [UUID: RecordOverview] = [:]
            for row in allRows {
                guard let id = row["habitId"] as? UUID else { continue }
                overviews[id] = RecordOverview(
                    total: row["total"] as? Int ?? 0,
                    earliest: row["earliest"] as? Date,
                    latest: row["latest"] as? Date,
                    recent30: recentByHabit[id] ?? 0
                )
            }
            return overviews
        }
    }

    /// 获取指定时间范围内的所有习惯记录（不带 habitId 过滤，跨习惯；半开区间 [start, end)）
    ///
    /// 用于日历聚合：遍历所有习惯打卡记录。习惯名等信息由调用方用 habitMap 反查
    /// （不依赖 record.habit 关系，复刻 fetchHabitRecords() 的稳定做法）。
    /// 注意：与 getRecords(for:in:) 的闭区间不同，这里用半开 [start, end) 统一日历语义。
    func getRecords(from start: Date, to end: Date) -> [HabitRecord] {
        let request = HabitRecord.fetchRequest()
        request.predicate = NSPredicate(
            format: "date >= %@ AND date < %@ AND deletedAt == nil",
            start as NSDate,
            end as NSDate
        )
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
        return Self.deduplicatingRows((try? context.fetch(request)) ?? [])
    }

    /// 获取所有未归档习惯（用于日历聚合建 habitMap 反查 record.habitId → Habit）
    func getActiveHabits() -> [Habit] {
        let request = Habit.fetchRequest()
        request.predicate = NSPredicate(format: "isArchived == NO AND deletedAt == nil")
        return Self.deduplicatingCopies((try? context.fetch(request)) ?? [])
    }
    
    // MARK: - Statistics
    
    /// 获取今日完成状态（打卡型）
    func isTodayCompleted(for habit: Habit) -> Bool {
        guard habit.isCheckInType else { return false }
        return findTodayCheckInRecord(for: habit)?.isCompleted ?? false
    }
    
    /// 获取今日数值（数值型）
    /// - 计数类：返回今日总和
    /// - 测量类：返回今日最新值
    func getTodayValue(for habit: Habit) -> Double? {
        guard habit.isNumericType else { return nil }

        let todayRecords = getTodayRecords(for: habit)
        guard !todayRecords.isEmpty else { return nil }

        if habit.isCountType {
            // 计数类：求和
            return todayRecords.compactMap { $0.valueDouble }.filter(\.isFinite).reduce(0, +)
        } else {
            // 测量类：取最新有效值，避免空记录遮住当天真实测量值
            return todayRecords.lazy.compactMap(\.valueDouble).first(where: \.isFinite)
        }
    }

    /// 获取历史最新值（测量类数值型）
    /// - Returns: 最新的记录值，如果没有记录则返回 nil
    func getLatestValue(for habit: Habit) -> Double? {
        guard habit.isNumericType && !habit.isCountType else { return nil }

        let request = HabitRecord.fetchRequest()
        request.predicate = NSPredicate(
            format: "habitId == %@ AND value != nil AND deletedAt == nil",
            habit.id as CVarArg
        )
        // 同日多条（补记修正当日值）时取 createdAt 最新的，保证「后补覆盖前值」确定
        request.sortDescriptors = [
            NSSortDescriptor(key: "date", ascending: false),
            NSSortDescriptor(key: "createdAt", ascending: false)
        ]
        request.fetchLimit = 1

        return try? context.fetch(request).first?.valueDouble
    }

    /// 获取指定日期之前的历史最新值（测量类数值型）——量化目标创建时抓基线用
    func getLatestValue(for habit: Habit, before date: Date) -> Double? {
        guard habit.isNumericType && !habit.isCountType else { return nil }

        let request = HabitRecord.fetchRequest()
        request.predicate = NSPredicate(
            format: "habitId == %@ AND value != nil AND date < %@ AND deletedAt == nil",
            habit.id as CVarArg,
            date as NSDate
        )
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
        request.fetchLimit = 1

        return try? context.fetch(request).first?.valueDouble
    }
    
    /// 计算连续天数（打卡型）。「今天」与逐日判定均按习惯结算时间归属
    func calculateStreak(for habit: Habit) -> Int {
        guard habit.isCheckInType else { return 0 }

        let calendar = Calendar.current
        let completedDays = completedDaySet(for: habit)
        var streak = 0
        var checkDate = habit.currentDay(calendar: calendar)

        if habit.isBadHabit {
            // 坏习惯：连续未打卡天数（连续控制住的天数）
            // 今天已打卡（做了坏事）→ 从昨天开始倒查
            let todayCompleted = isTodayCompleted(for: habit)
            if todayCompleted {
                guard let yesterday = calendar.date(byAdding: .day, value: -1, to: checkDate) else {
                    return 0
                }
                checkDate = yesterday
            }

            // 创建日之前不存在「克制」：0 记录的新坏习惯只累计创建以来的天数，不顶满回溯上限
            let creationDay = habit.creationDay(calendar: calendar)
            let maxLookback = 3650
            for _ in 0..<maxLookback {
                let dayStart = checkDate
                guard dayStart >= creationDay else { break }

                if completedDays.contains(calendar.startOfDay(for: dayStart)) {
                    // 有打卡记录（做了坏事）→ 中断连续控制
                    break
                } else if habit.isDayPaused(dayStart) {
                    // 冻结日：不算克制、不计数，继续向前
                } else {
                    streak += 1
                }

                guard let previousDay = calendar.date(byAdding: .day, value: -1, to: checkDate) else { break }
                checkDate = previousDay
            }

            return streak
        }

        // 好习惯：原始逻辑（连续打卡天数）
        // 今天未完成 → 从昨天开始倒查
        let todayCompleted = isTodayCompleted(for: habit)
        if !todayCompleted {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: checkDate) else {
                return 0
            }
            checkDate = yesterday
        }

        // 向前逐天检查，最多追溯 3650 天（防止极端情况）
        let maxLookback = 3650
        for _ in 0..<maxLookback {
            let dayStart = checkDate

            if completedDays.contains(calendar.startOfDay(for: dayStart)) {
                streak += 1
            } else if habit.isDayPaused(dayStart) {
                // 冻结日：不算断、不计数，继续向前（暂停当天已打卡的场景在上方 hasRecord 分支正常计数）
            } else {
                break
            }

            guard let previousDay = calendar.date(byAdding: .day, value: -1, to: checkDate) else { break }
            checkDate = previousDay
        }

        return streak
    }

    /// 根据习惯频率计算连续坚持信息（打卡型）
    /// 每日习惯：连续打卡天数
    /// 每周习惯：连续达标周数（每周完成次数 >= 目标次数）
    /// 每月习惯：连续达标月数（每月完成次数 >= 目标次数）
    func calculateStreakInfo(for habit: Habit) -> HabitStreak {
        guard habit.isCheckInType else { return .zero() }

        let frequency = habit.habitFrequency
        let target = max(habit.targetCountValue ?? 1, 1)

        switch frequency {
        case .daily:
            let days = calculateStreak(for: habit)
            return HabitStreak(value: days, unit: .day)
        case .weekly:
            let weeks = calculatePeriodicStreak(
                for: habit, target: target,
                periodComponent: .weekOfYear,
                periodCount: { [weak self] habit, start, end in
                    self?.countDistinctCompletionDays(for: habit, from: start, to: end) ?? 0
                }
            )
            return HabitStreak(value: weeks, unit: .week)
        case .monthly:
            let months = calculatePeriodicStreak(
                for: habit, target: target,
                periodComponent: .month,
                periodCount: { [weak self] habit, start, end in
                    self?.countDistinctCompletionDays(for: habit, from: start, to: end) ?? 0
                }
            )
            return HabitStreak(value: months, unit: .month)
        }
    }

    // MARK: - 周期连续性私有方法

    /// 某日期所属自然周期的 [start, end) 区间（.weekOfYear=自然周 / .month=自然月）。
    /// streak 与习惯提醒调度共用，保证周期切分口径一致。
    static func periodInterval(periodComponent: Calendar.Component, containing date: Date, calendar: Calendar) -> (start: Date, end: Date)? {
        guard let interval = calendar.dateInterval(of: periodComponent, for: date) else { return nil }
        return (interval.start, interval.end)
    }

    /// 统计 [start, end) 范围内的不同打卡天数（按归属日）。
    /// streak 与习惯提醒调度（周频/月频本周期进度）共用。
    func countDistinctCompletionDays(for habit: Habit, from start: Date, to end: Date) -> Int {
        let calendar = Calendar.current
        guard let lastDay = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: end)) else { return 0 }
        let distinctDays = Set(
            records(for: habit, from: start, through: lastDay)
                .filter(\.isCompleted)
                .map { $0.attributedDay(dayEndMinutes: habit.dayEndMinutes, calendar: calendar) }
        )
        return distinctDays.count
    }

    /// 通用周期连续性计算（周/月复用）
    /// - Parameters:
    ///   - habit: 习惯
    ///   - target: 每周期目标次数
    ///   - periodComponent: .weekOfYear 或 .month
    ///   - periodCount: 计算某周期内完成次数的闭包
    private func calculatePeriodicStreak(
        for habit: Habit,
        target: Int,
        periodComponent: Calendar.Component,
        periodCount: (Habit, Date, Date) -> Int
    ) -> Int {
        let calendar = HabitStatsDisplaySettings.shared.weekCalendar
        let today = habit.currentDay(calendar: calendar)

        // 计算当前周期区间（切分口径与提醒调度共用，见 periodInterval）
        guard let currentPeriod = Self.periodInterval(periodComponent: periodComponent, containing: today, calendar: calendar) else {
            return 0
        }
        let currentPeriodStart = currentPeriod.start
        let currentPeriodEnd = currentPeriod.end

        // 判断当前周期是否已达标，决定起始检查周期
        let currentCount = periodCount(habit, currentPeriodStart, currentPeriodEnd)
        var checkPeriodStart: Date

        if currentCount >= target {
            checkPeriodStart = currentPeriodStart
        } else {
            guard let prevPeriod = Self.periodInterval(periodComponent: periodComponent,
                                                       containing: currentPeriodStart.addingTimeInterval(-1), calendar: calendar) else {
                return 0
            }
            checkPeriodStart = prevPeriod.start
        }

        var streak = 0
        let maxLookback = periodComponent == .weekOfYear ? 520 : 120
        // 创建日之前的周期不可能有记录：坏习惯不得凭空累计（好习惯在首个空周期自然中断，此下限对其无影响）
        let creationDay = habit.creationDay(calendar: calendar)

        for _ in 0..<maxLookback {
            guard let period = Self.periodInterval(periodComponent: periodComponent,
                                                   containing: checkPeriodStart, calendar: calendar) else { break }
            let periodEnd = period.end
            guard periodEnd > creationDay else { break }
            // 整个周期都落在暂停窗口内 → 不参与判定（冻结：不断、不涨）
            if isPeriodFullyPaused(habit, periodStart: checkPeriodStart, periodEnd: periodEnd, calendar: calendar) {
                guard let prevPeriod = Self.periodInterval(periodComponent: periodComponent,
                                                           containing: checkPeriodStart.addingTimeInterval(-1), calendar: calendar) else { break }
                checkPeriodStart = prevPeriod.start
                continue
            }
            // 部分冻结的周期：冻结日不承担打卡义务，目标按可打卡天数比例折算（向上取整）。
            // 暂停横跨周格时（如周日为一周之始，9/28~10/4 盖住上礼拜 6/7 天），砍剩一两天的
            // 周期仍按满额目标判负必然误伤——冻结语义必须同时作用于天数和目标。
            let periodDays = periodComponent == .weekOfYear ? HabitFrequency.weekly.periodDays
                : calendar.dateComponents([.day], from: checkPeriodStart, to: periodEnd).day ?? 0
            let lastDay = calendar.date(byAdding: .day, value: -1, to: periodEnd) ?? checkPeriodStart
            let frozenDays = pausedDayCount(for: habit, in: checkPeriodStart...lastDay)
            let effectiveTarget: Int
            if frozenDays > 0, periodDays > 0 {
                effectiveTarget = max(1, Int(ceil(Double(target) * Double(periodDays - frozenDays) / Double(periodDays))))
            } else {
                effectiveTarget = target
            }
            let count = periodCount(habit, checkPeriodStart, periodEnd)
            guard count >= effectiveTarget else { break }

            streak += 1
            guard let prevPeriod = Self.periodInterval(periodComponent: periodComponent,
                                                       containing: checkPeriodStart.addingTimeInterval(-1), calendar: calendar) else { break }
            checkPeriodStart = prevPeriod.start
        }

        return streak
    }

    /// 周期内每一天是否都在暂停窗口内（整周期冻结判定）
    private func isPeriodFullyPaused(_ habit: Habit, periodStart: Date, periodEnd: Date, calendar: Calendar) -> Bool {
        var day = calendar.startOfDay(for: periodStart)
        let end = calendar.startOfDay(for: periodEnd)
        while day < end {
            if !habit.isDayPaused(day, calendar: calendar) { return false }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { return false }
            day = next
        }
        return true
    }

    /// 计算周期内完成次数（打卡型）
    func calculatePeriodCompletionCount(for habit: Habit, range: HabitDateRange) -> Int {
        calculatePeriodCompletionCount(for: habit, dateRange: range.dateRange())
    }

    /// 计算指定日期区间内完成次数（打卡型）
    func calculatePeriodCompletionCount(for habit: Habit, dateRange: ClosedRange<Date>?) -> Int {
        guard habit.isCheckInType else { return 0 }
        
        let records = getRecords(for: habit, in: dateRange)
        return records.filter { $0.isCompleted }.count
    }
    
    /// 计算周期统计（数值型，基于每日聚合）
    func calculatePeriodStats(for habit: Habit, range: HabitDateRange) -> HabitPeriodStats {
        calculatePeriodStats(for: habit, dateRange: range.dateRange())
    }

    /// 计算指定日期区间统计（数值型，基于每日聚合）
    func calculatePeriodStats(for habit: Habit, dateRange: ClosedRange<Date>?) -> HabitPeriodStats {
        let records = getRecords(for: habit, in: dateRange)
        let dailyValues = aggregateDailyNumericValues(for: habit, records: records)

        guard !dailyValues.isEmpty else {
            return HabitPeriodStats(
                total: 0,
                average: 0,
                min: 0,
                max: 0,
                count: 0,
                latestValue: nil,
                earliestValue: nil
            )
        }

        let aggregatedValues = dailyValues.map(\.value)
        let total = aggregatedValues.reduce(0, +)
        let average = total / Double(aggregatedValues.count)
        let minVal = aggregatedValues.min() ?? 0
        let maxVal = aggregatedValues.max() ?? 0

        // 按日期排序获取首尾值
        let earliest = dailyValues.first?.value
        let latest = dailyValues.last?.value

        return HabitPeriodStats(
            total: total,
            average: average,
            min: minVal,
            max: maxVal,
            count: aggregatedValues.count,
            latestValue: latest,
            earliestValue: earliest
        )
    }
    
    /// 获取按日聚合的数据（用于图表）
    func getDailyAggregatedData(for habit: Habit, range: HabitDateRange) -> [DailyHabitData] {
        getDailyAggregatedData(for: habit, dateRange: range.dateRange())
    }

    /// 获取指定日期区间的按日聚合数据（用于图表）
    func getDailyAggregatedData(for habit: Habit, dateRange: ClosedRange<Date>?) -> [DailyHabitData] {
        guard habit.isNumericType else { return [] }
        let records = getRecords(for: habit, in: dateRange)
        return aggregateDailyNumericValues(for: habit, records: records)
    }

    /// 详情统计、趋势图和统计总览共享同一套数值口径（样本时刻为归属时刻，按习惯结算时间切天）。
    func aggregateDailyNumericValues(for habit: Habit, records: [HabitRecord],
                                     calendar: Calendar = .current) -> [DailyHabitData] {
        guard habit.isNumericType else { return [] }
        let dayEnd = habit.dayEndMinutes
        return HabitNumericAggregator.aggregateDaily(
            samples: records.map {
                HabitNumericSample(date: $0.attributedMoment(dayEndMinutes: dayEnd, calendar: calendar),
                                   value: $0.valueDouble, recordedAt: $0.createdAt)
            },
            calendar: calendar, isCountOnDay: habit.isCountType(on:)
        )
        .map { DailyHabitData(date: $0.date, value: $0.value) }
    }
    
    /// 获取今日习惯完成进度（打卡型 + 数值型）
    /// - 打卡型：今日有 isCompleted==YES 记录即算完成
    /// - 数值型：今日有记录即算完成（功能鼓励「保持记录」，与数值大小/是否达标无关）
    func getTodayCheckInProgress(visibleHabitIds: [UUID]? = nil) -> (completed: Int, total: Int) {
        let visibleSet: Set<UUID>? = {
            guard let visible = visibleHabitIds, !visible.isEmpty else { return nil }
            return Set(visible)
        }()
        func isVisible(_ id: UUID) -> Bool { visibleSet?.contains(id) ?? true }

        let checkInHabits = activeHabits.filter { $0.isCheckInType && isVisible($0.id) }
        let numericHabits = activeHabits.filter { $0.isNumericType && isVisible($0.id) }

        let total = checkInHabits.count + numericHabits.count
        guard total > 0 else { return (0, 0) }

        // 打卡型完成数：单次 fetch，各习惯按自己的结算时间判「今天」
        let checkInCompleted = countCheckedHabits(checkInHabits)
        // 数值型完成数：今日有记录即算（功能鼓励「保持记录」，与数值大小/是否达标无关）
        let numericCompleted = numericHabits.filter { hasTodayNumericRecord($0) }.count

        return (checkInCompleted + numericCompleted, total)
    }

    /// 本周（含今日）各习惯逐日完成情况，供磁贴点阵一次取用
    /// 返回 habitId -> [当天是否有记录]，下标 0 = 本周第一天（习惯设置），末位 = 今天。
    /// 周格按自然日排布；记录按各习惯的结算时间归属到格子
    func getWeekCompletionPatterns() -> [UUID: [Bool]] {
        guard isReady, !activeHabits.isEmpty else { return [:] }

        let calendar = HabitStatsDisplaySettings.shared.weekCalendar
        let today = calendar.startOfDay(for: Date())
        guard let week = calendar.dateInterval(of: .weekOfYear, for: today) else { return [:] }
        let dayEndById = Dictionary(activeHabits.map { ($0.id, $0.dayEndMinutes) }, uniquingKeysWith: { first, _ in first })
        let maxDayEnd = dayEndById.values.max() ?? 0

        let request = HabitRecord.fetchRequest()
        // 打卡型周点阵口径：只认完成记录。取消打卡保留记录行（isCompleted 翻回
        // NO 以便恢复备注），漏掉这个过滤会让取消后点阵仍把当天画成已打。
        // 真实 date 上界按最大结算时长外扩，结算前的凌晨打卡才能归回前一天的格子
        request.predicate = NSPredicate(
            format: "date >= %@ AND date < %@ AND deletedAt == nil AND isCompleted == YES",
            week.start as NSDate,
            week.end.addingTimeInterval(TimeInterval(maxDayEnd) * 60) as NSDate
        )
        let records = (try? context.fetch(request)) ?? []
        guard !records.isEmpty else { return [:] }

        let days = (0...HabitStatsDisplaySettings.weekdayColumn(for: today, calendar: calendar)).compactMap { offset in
            calendar.date(byAdding: .day, value: offset, to: week.start).map { calendar.startOfDay(for: $0) }
        }
        var hitDaysByHabit: [UUID: Set<Date>] = [:]
        for record in records {
            guard let dayEnd = dayEndById[record.habitId] else { continue }
            let recordDay = record.attributedDay(dayEndMinutes: dayEnd, calendar: calendar)
            guard recordDay >= week.start, recordDay <= today else { continue }
            hitDaysByHabit[record.habitId, default: []].insert(recordDay)
        }
        return hitDaysByHabit.mapValues { hitDays in
            days.map { hitDays.contains($0) }
        }
    }

    /// 今日目标贡献：今天有打卡/记录、且关联了目标的习惯数。
    /// 复用与 getTodayCheckInProgress 相同的今日完成判定逻辑，保持口径一致。
    func getTodayGoalHabitContribution() -> (habitCount: Int, goalCount: Int) {
        let goalHabits = activeHabits.filter { !$0.isArchived && $0.goal != nil }
        guard !goalHabits.isEmpty else { return (0, 0) }

        let checkInCompleted = goalHabits.filter { $0.isCheckInType && isTodayCompleted(for: $0) }
        let numericCompleted = goalHabits.filter { $0.isNumericType && hasTodayNumericRecord($0) }
        let completedHabits = checkInCompleted + numericCompleted

        let goalIds = Set(completedHabits.compactMap { $0.goal?.id })
        return (completedHabits.count, goalIds.count)
    }

    /// 数值型习惯今日是否有记录
    private func hasTodayNumericRecord(_ habit: Habit) -> Bool {
        getTodayValue(for: habit) != nil
    }

    /// 分正负向统计今日打卡型习惯进度
    /// - positive: 正向习惯（completed = 今日已打卡数）
    /// - negative: 负向习惯（checked = 今日已发生数）
    func getTodayCheckInSplit() -> (
        positive: (completed: Int, total: Int),
        negative: (checked: Int, total: Int)
    ) {
        let positiveHabits = activeHabits.filter { $0.isCheckInType && !$0.isBadHabit }
        let negativeHabits = activeHabits.filter { $0.isCheckInType && $0.isBadHabit }

        return (
            (countCheckedHabits(positiveHabits), positiveHabits.count),
            (countCheckedHabits(negativeHabits), negativeHabits.count)
        )
    }

    /// 统计给定习惯中「今天」有完成打卡的习惯数。各习惯按自己的结算时间判今天：
    /// 真实 date 上取全部今日窗口的并集作单次 fetch 超集，再逐行按归属日判定
    private func countCheckedHabits(_ habits: [Habit]) -> Int {
        guard !habits.isEmpty else { return 0 }

        let calendar = Calendar.current
        let now = Date()
        var windowByHabit: [UUID: (day: Date, dayEnd: Int)] = [:]
        var fetchStart = Date.distantFuture
        var fetchEnd = Date.distantPast
        for habit in habits {
            let day = habit.currentDay(now: now, calendar: calendar)
            windowByHabit[habit.id] = (day, habit.dayEndMinutes)
            let window = HabitDayAttribution.rawFetchWindow(
                firstDay: day, lastDay: day, dayEndMinutes: habit.dayEndMinutes, calendar: calendar
            )
            fetchStart = min(fetchStart, window.start)
            fetchEnd = max(fetchEnd, window.end)
        }

        let request = NSFetchRequest<NSDictionary>(entityName: "HabitRecord")
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["habitId", "date", "isRetroactive"]
        request.predicate = NSPredicate(
            format: "habitId IN %@ AND date >= %@ AND date < %@ AND isCompleted == YES AND deletedAt == nil",
            Array(windowByHabit.keys) as NSArray,
            fetchStart as NSDate,
            fetchEnd as NSDate
        )

        do {
            var checked: Set<UUID> = []
            for row in try context.fetch(request) {
                guard let habitId = row["habitId"] as? UUID,
                      let date = row["date"] as? Date,
                      let window = windowByHabit[habitId] else { continue }
                let isRetroactive = (row["isRetroactive"] as? NSNumber)?.boolValue ?? false
                let day = calendar.startOfDay(for: HabitDayAttribution.attributedMoment(
                    recordDate: date, isRetroactive: isRetroactive,
                    dayEndMinutes: window.dayEnd, calendar: calendar
                ))
                if day == window.day { checked.insert(habitId) }
            }
            return checked.count
        } catch {
            logger.error("统计习惯打卡失败: \(error)")
            return 0
        }
    }
    

    // MARK: - Notifications

    /// 发送数据变更通知
    func notifyDataChange(habitId: UUID? = nil) {
        // 触发 objectWillChange，让仅依赖 @ObservedObject（未监听 NotificationCenter）的视图
        // 如 KanbanProgressHero 在打卡后实时刷新；既有通过 .habitDataDidChange 监听的视图不受影响
        objectWillChange.send()
        NotificationCenter.default.post(name: .habitDataDidChange, object: habitId)
    }
}


// MARK: - Update Model

/// 习惯更新参数
struct HabitUpdates {
    var type: HabitType?
    var name: String?
    var icon: String?
    var color: String?
    var frequency: HabitFrequency?
    var targetCount: Int?
    var targetValue: Double?
    var unit: String?
    var aggregationType: HabitAggregationType?
    var isBadHabit: Bool?
    /// 打卡提醒模式（nil = 不更新）
    var reminderMode: HabitReminderMode?
    /// 单独提醒时间（nil = 不更新）
    var reminderTime: (hour: Int, minute: Int)?
    /// 每日结算时间（nil = 不更新；0:00 = 自然日）
    var dayEndTime: (hour: Int, minute: Int)?
}

// MARK: - Statistics Models

/// 周期统计数据
struct HabitPeriodStats {
    let total: Double
    let average: Double
    let min: Double
    let max: Double
    let count: Int
    let latestValue: Double?
    let earliestValue: Double?
    
    /// 变化量（最新值 - 最早值）
    var change: Double? {
        guard let latest = latestValue, let earliest = earliestValue else { return nil }
        return latest - earliest
    }
}

/// 每日聚合数据（用于图表）
struct DailyHabitData: Identifiable, Equatable {
    let date: Date
    let value: Double
    
    var id: Date { date }
    
    /// 格式化日期（MM-dd）
    var formattedDate: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd"
        return formatter.string(from: date)
    }
}

// MARK: - 习惯日历（时区钉定）

/// 习惯「一天」的基准时区，钉在北京时间。
/// 暂停窗口的起点/终点、定时恢复的到期比较都必须用同一套日界：2026-10 国庆出境期间
/// 定时暂停在东九区到点自动恢复，窗口边界按当地零点写入，回国后天格判定整体位移，
/// 冻结周破出半个洞导致断签。写入侧钉定后，窗口数据不再随时区漂移。
enum HabitDayClock {
    static var calendar: Calendar {
        var calendar = Calendar.current
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? calendar.timeZone
        return calendar
    }

    static func startOfDay(_ date: Date) -> Date {
        calendar.startOfDay(for: date)
    }
}

// MARK: - 暂停窗口边界自愈

/// 把异时区写出的非整日窗口边界对齐回北京时间整日界（起点向下取整、终点向上进位，
/// 只放宽不收紧）。幂等：已对齐的边界不动。随数据加载运行，写坏的窗口在回国后
/// 首次加载即被修复，无需一次性迁移。
enum HabitPauseWindowRepair {
    private static var calendar: Calendar { HabitDayClock.calendar }

    static func repairIfNeeded(context: NSManagedObjectContext) {
        let request = Habit.fetchRequest()
        let habits = (try? context.fetch(request)) ?? []

        var didChange = false
        for habit in habits {
            let windows = habit.pauseWindows
            guard !windows.isEmpty else { continue }

            var repaired: [HabitPauseWindow] = []
            var changed = false
            for var window in windows {
                guard let end = window.endDate else {
                    repaired.append(window)
                    continue
                }
                let snappedStart = calendar.startOfDay(for: window.startDate)
                var snappedEnd = calendar.startOfDay(for: end)
                if snappedEnd != end {
                    snappedEnd = calendar.date(byAdding: .day, value: 1, to: snappedEnd) ?? end
                }
                if window.startDate != snappedStart {
                    window.startDate = snappedStart
                    changed = true
                }
                if end != snappedEnd {
                    window.endDate = snappedEnd
                    changed = true
                }
                repaired.append(window)
            }

            if changed {
                habit.pauseWindows = repaired
                didChange = true
            }
        }

        if didChange {
            try? context.save()
        }
    }
}

// MARK: - Errors

enum HabitError: LocalizedError {
    case invalidData
    case notFound
    case saveFailed
    case habitIsPaused
    case unitChangeRequiresNewSeries

    var errorDescription: String? {
        switch self {
        case .invalidData: return String(localized: "数据无效")
        case .notFound: return String(localized: "习惯不存在")
        case .saveFailed: return String(localized: "保存失败")
        case .habitIsPaused: return String(localized: "习惯已暂停，恢复后即可继续记录")
        case .unitChangeRequiresNewSeries: return String(localized: "这项习惯已有数值记录。请沿用原单位，或用新单位另建习惯。")
        }
    }
}


@MainActor
extension HabitRepository {
    /// 编辑/删除只在隔离 context 暂存，保存失败不让主界面读到未落库的修改。
    func changePersistedRecord(_ record: HabitRecord, delete: Bool, value: Double? = nil, note: String? = nil) throws {
        guard record.managedObjectContext != nil, !record.isDeleted, record.deletedAt == nil else { throw HabitError.notFound }
        let recordID = record.objectID, habitID = record.habitId
        let isolated = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        isolated.persistentStoreCoordinator = context.persistentStoreCoordinator
        guard let target = try isolated.existingObject(with: recordID) as? HabitRecord,
              target.deletedAt == nil else { throw HabitError.notFound }
        let parent: Habit
        if let linked = target.habit {
            guard linked.id == habitID, linked.deletedAt == nil else { throw HabitError.notFound }
            parent = linked
        } else {
            // 导入和旧记录可能只有 habitId，编辑与撤销沿用取数时的归属。
            let request = Habit.fetchRequest()
            request.predicate = NSPredicate(format: "id == %@ AND deletedAt == nil", habitID as CVarArg)
            request.fetchLimit = 1
            guard let matching = try isolated.fetch(request).first else { throw HabitError.notFound }
            parent = matching
        }
        if delete { isolated.delete(target) }
        else {
            if !parent.isCheckInType, let value {
                let day = target.attributedDay(dayEndMinutes: parent.dayEndMinutes, calendar: .current)
                guard value.isFinite, parent.isCountType(on: day) ? value > 0 : value >= 0 else {
                    throw HabitError.invalidData
                }
                target.valueDouble = value
            }
            target.note = note
        }
        let parentID = parent.objectID
        try isolated.save()
        let changes: [String: Any] = delete
            ? [NSDeletedObjectsKey: [recordID], NSUpdatedObjectsKey: [parentID]]
            : [NSUpdatedObjectsKey: [recordID]]
        NSManagedObjectContext.mergeChanges(fromRemoteContextSave: changes, into: [context])
        notifyDataChange(habitId: habitID)
    }
}
