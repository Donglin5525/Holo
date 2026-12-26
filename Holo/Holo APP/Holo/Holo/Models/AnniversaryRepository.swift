//
//  AnniversaryRepository.swift
//  Holo
//
//  纪念日模块数据仓库
//  所有 Core Data 操作均在主线程 viewContext 执行，避免跨线程访问
//

import Foundation
import CoreData
import Combine
import os.log

// MARK: - 通知名称

nonisolated extension Notification.Name {
    /// 纪念日数据变更通知（新增/编辑/删除时发送）
    static let anniversaryDataDidChange = Notification.Name("anniversaryDataDidChange")
    /// 请求打开新增纪念日表单（TasksView 底部 Tab「+」在纪念日页转发，避免双层 sheet 冲突）
    static let anniversaryRequestAdd = Notification.Name("anniversaryRequestAdd")
}

// MARK: - AnniversaryRepository

/// 纪念日模块数据仓库
/// 不使用 ObservableObject——数据变更完全靠 NotificationCenter 广播驱动 UI 刷新，
/// 与财务模块（FinanceRepository）保持一致，避免 sheet dismiss 过程中
/// @Published 触发 objectWillChange 导致主线程死锁。
@MainActor
class AnniversaryRepository {

    private let logger = Logger(subsystem: "com.holo.app", category: "AnniversaryRepository")

    // MARK: - Singleton

    static let shared = AnniversaryRepository()

    // MARK: - Properties

    /// 所有有效的纪念日（未删除、未归档）
    private(set) var activeAnniversaries: [Anniversary] = []

    /// 测试可注入独立上下文；生产单例始终使用 CoreDataStack 主上下文。
    private let contextOverride: NSManagedObjectContext?

    var context: NSManagedObjectContext {
        contextOverride ?? CoreDataStack.shared.viewContext
    }

    // MARK: - Initialization

    private init() {
        contextOverride = nil
    }

    /// 模块内测试入口
    init(context: NSManagedObjectContext) {
        self.contextOverride = context
    }

    /// 初始化加载（进入模块时调用）
    func setup() {
        registerCloudSyncRefreshIfNeeded()
        loadActiveAnniversaries()
        rescheduleNotificationsIfNeeded()
    }

    // MARK: - iCloud 远程变更刷新

    /// 新设备上 CloudKit 后台导入晚于首次加载：anniversaryDataDidChange 只在本地写入时发，
    /// 不监听远程变更会让纪念日列表停在空态。订阅统一中继，防抖后重拉、重排通知并广播。
    private var cloudSyncObserver: NSObjectProtocol?

    private func registerCloudSyncRefreshIfNeeded() {
        // 测试注入的独立 context 不挂共享 store，不订阅
        guard cloudSyncObserver == nil, contextOverride == nil else { return }
        cloudSyncObserver = CloudImportRelay.shared.addObserver { [weak self] in
            Task { @MainActor in self?.reloadAfterCloudSync() }
        }
    }

    private func reloadAfterCloudSync() {
        loadActiveAnniversaries()
        rescheduleNotificationsIfNeeded()
        NotificationCenter.default.post(name: .anniversaryDataDidChange, object: nil)
    }

    /// 冷启动全量重排纪念日通知（提醒 + 里程碑）。
    /// 农历重复与里程碑都是一次性通知，跨年后需重排；幂等（先移除再排），30 分钟节流。
    private var lastNotificationRescheduleAt: Date?
    private func rescheduleNotificationsIfNeeded() {
        if let last = lastNotificationRescheduleAt, Date().timeIntervalSince(last) < 1800 { return }
        lastNotificationRescheduleAt = Date()
        let payloads = activeAnniversaries.map { makeReminderPayload($0) }
        guard !payloads.isEmpty else { return }
        Task {
            for payload in payloads {
                await TodoNotificationService.shared.scheduleAnniversaryNotifications(for: payload)
            }
        }
    }

    // MARK: - 查询

    /// 加载所有有效纪念日（未删除未归档），按业务规则排序
    func loadActiveAnniversaries() {
        activeAnniversaries = allAnniversaries(includeArchived: false, includeDeleted: false)
    }

    /// 查询纪念日
    /// - Parameters:
    ///   - includeArchived: 是否包含已归档
    ///   - includeDeleted: 是否包含已软删除
    /// - Returns: 排序后的纪念日数组
    func allAnniversaries(includeArchived: Bool = false, includeDeleted: Bool = false) -> [Anniversary] {
        let request = Anniversary.fetchRequest()
        var predicates: [NSPredicate] = []
        if !includeDeleted {
            predicates.append(NSPredicate(format: "deletedAt == nil"))
        }
        if !includeArchived {
            predicates.append(NSPredicate(format: "isArchived == NO"))
        }
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        request.sortDescriptors = [
            NSSortDescriptor(key: "isPinned", ascending: false),   // 置顶在前
            NSSortDescriptor(key: "date", ascending: true)          // 按日期
        ]
        return DuplicateRowFilter.deduplicatingCopies((try? context.fetch(request)) ?? [])
    }

    /// 按 ID 获取单个纪念日
    func anniversary(by id: UUID) -> Anniversary? {
        let request = Anniversary.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@ AND deletedAt == nil", id as CVarArg)
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }

    /// 业务排序后的列表（供 UI 展示：置顶在前，再按距今天数升序）
    var sortedForDisplay: [Anniversary] {
        activeAnniversaries.sorted { a, b in
            // 置顶优先
            if a.isPinned != b.isPinned { return a.isPinned }
            // 同置顶状态下，按距今天数升序（倒数在前，累计在后）
            let aDays = a.daysFromToday()
            let bDays = b.daysFromToday()
            // 正数（未来）排在负数（过去）前
            if aDays >= 0 && bDays < 0 { return true }
            if aDays < 0 && bDays >= 0 { return false }
            // 同为正数，小的在前；同为负数，绝对值小的在前（更近的过去）
            return abs(aDays) < abs(bDays)
        }
    }

    // MARK: - CRUD
    // 与 FinanceRepository 完全一致的简单模式：
    // 主线程 viewContext 直接操作，方法 async throws，由调用方包在 Task {} 里执行。
    // 不做后台上下文切换——那是卡死的来源（在主线程直接调 private queue context 的 save）。

    /// 新增纪念日
    /// - Returns: 创建的纪念日对象
    @discardableResult
    func addAnniversary(
        title: String,
        date: Date,
        type: AnniversaryType,
        icon: String? = nil,
        color: String? = nil,
        note: String? = nil,
        isPinned: Bool = false,
        repeatYearly: Bool? = nil,
        isLunar: Bool = false,
        reminderEnabled: Bool = false,
        reminderDaysBefore: Int16 = 0,
        generateTask: Bool = false
    ) async throws -> Anniversary {
        let item = Anniversary.create(
            in: context,
            title: title,
            date: date,
            type: type,
            icon: icon,
            color: color,
            note: note,
            isPinned: isPinned,
            repeatYearly: repeatYearly,
            isLunar: isLunar,
            reminderEnabled: reminderEnabled,
            reminderDaysBefore: reminderDaysBefore,
            generateTask: generateTask
        )
        try context.save()
        loadActiveAnniversaries()
        notifyDataChange()
        // 调度通知（纯值快照，跨上下文安全）
        scheduleNotifications(for: item)
        return item
    }

    /// 为一条纪念日排提醒与里程碑通知（新增/编辑后统一入口）
    private func scheduleNotifications(for item: Anniversary) {
        TodoNotificationService.shared.cancelAnniversaryNotifications(for: item.id)
        let payload = makeReminderPayload(item)
        Task { await TodoNotificationService.shared.scheduleAnniversaryNotifications(for: payload) }
    }

    /// 写下新的一圈后重排通知（提醒文案会带上最近写下的话）
    func rescheduleNotifications(for item: Anniversary) {
        scheduleNotifications(for: item)
    }

    /// 通知快照：带上年轮里最近一句话（只给每年重复的纪念日；截断到 40 字）
    private func makeReminderPayload(_ item: Anniversary) -> TodoNotificationService.AnniversaryReminderPayload {
        var line: String?
        if item.repeatYearly {
            let latest = AnniversaryRingStore.shared.rings(for: item.id)
                .last { !$0.text.isEmpty }?.text
            line = latest.map { $0.count > 40 ? String($0.prefix(40)) + "…" : $0 }
        }
        return TodoNotificationService.AnniversaryReminderPayload(item, memoryLine: line)
    }

    /// 更新纪念日
    func updateAnniversary(
        _ item: Anniversary,
        title: String? = nil,
        date: Date? = nil,
        type: AnniversaryType? = nil,
        icon: String? = nil,
        color: String? = nil,
        note: String? = nil,
        isPinned: Bool? = nil,
        repeatYearly: Bool? = nil,
        isLunar: Bool? = nil,
        reminderEnabled: Bool? = nil,
        reminderDaysBefore: Int16? = nil,
        generateTask: Bool? = nil
    ) async throws {
        // 变更检测基线（赋值前记录），供保存后同步关联任务
        let oldTitle = item.title, oldIcon = item.icon, oldNote = item.note ?? ""
        let oldDate = item.date, oldType = item.type, oldRepeatYearly = item.repeatYearly
        let oldWillGenerate = item.reminderEnabled && item.generateTask

        if let title = title { item.title = title }
        if let date = date { item.date = date }
        if let type = type { item.type = type.rawValue }
        if let icon = icon { item.icon = icon }
        if let color = color { item.color = color }
        if let note = note { item.note = note.isEmpty ? nil : note }
        if let isPinned = isPinned { item.isPinned = isPinned }
        if let repeatYearly = repeatYearly { item.repeatYearly = repeatYearly }
        if let isLunar = isLunar { item.isLunar = isLunar }
        if let reminderEnabled = reminderEnabled { item.reminderEnabled = reminderEnabled }
        if let reminderDaysBefore = reminderDaysBefore { item.reminderDaysBefore = reminderDaysBefore }
        if let generateTask = generateTask { item.generateTask = generateTask }
        item.updatedAt = Date()
        try context.save()
        loadActiveAnniversaries()
        notifyDataChange()
        // 重新调度通知（先取消旧的，再按新配置排）
        scheduleNotifications(for: item)
        // 同步已生成的关联任务（已完成的历史不动，未完成的「计划」跟着新数据走）。
        // syncTasks 自身幂等：无变更时各分支都不会产生写操作。
        let copyChanged = (title.map { $0 != oldTitle } ?? false)
            || (icon.map { $0 != oldIcon } ?? false)
            || (note.map { $0 != oldNote } ?? false)
        let timingChanged = (date.map { !Calendar.current.isDate($0, inSameDayAs: oldDate) } ?? false)
            || (type.map { $0.rawValue != oldType } ?? false)
            || (repeatYearly.map { $0 != oldRepeatYearly } ?? false)
        let generationTurnedOn = item.reminderEnabled && item.generateTask && !oldWillGenerate
        await AnniversaryTaskGenerator.shared.syncTasks(
            for: item,
            copyChanged: copyChanged,
            timingChanged: timingChanged,
            generationTurnedOn: generationTurnedOn
        )
    }

    /// 软删除纪念日：进回收站（单条删除建批次，30 天内可在「设置 → 最近删除」整批恢复）。
    /// 年轮不动——恢复后原样回来；到期物理清除时由回收站一并带走。
    /// - Parameter deletingLinkedTasks: true = 已生成的关联任务随纪念日进同一批次
    ///   （同一次保存；恢复时一并回来、提醒重排），false = 关联任务原样保留
    func softDeleteAnniversary(_ item: Anniversary, deletingLinkedTasks: Bool = false) async throws {
        guard item.deletedAt == nil else { return }
        let now = Date()
        let linkedTasks = deletingLinkedTasks ? try aliveLinkedTasks(of: item.id) : []
        var deleted: [SoftDeletable] = [item]
        deleted += linkedTasks
        RecycleBinBatch.softDeleting(
            deleted,
            modules: linkedTasks.isEmpty ? [RecycleBinBatch.ModuleCode.anniversary]
                                         : [RecycleBinBatch.ModuleCode.anniversary, RecycleBinBatch.ModuleCode.task],
            summary: String(localized: "删除纪念日 · \(item.title.holoRecycleBinItemTitle)"),
            in: context,
            now: now
        )
        item.isSoftDeleted = true
        item.updatedAt = now
        for task in linkedTasks {
            task.deletedFlag = true
            task.updatedAt = now
        }
        try context.save()
        loadActiveAnniversaries()
        notifyDataChange()
        // 取消通知
        TodoNotificationService.shared.cancelAnniversaryNotifications(for: item.id)
        guard !linkedTasks.isEmpty else { return }
        // 连带删除的任务进了回收站：任务仓库的内存列表同步重载（与删目标同一做法），
        // 直接读这些列表的入口不必等下次进页才看不到它们
        TodoRepository.shared.loadActiveTasks()
        TodoRepository.shared.loadTrashedTasks()
        let taskIds = linkedTasks.map(\.id)
        Task { await TodoNotificationService.shared.cancelReminders(taskIDs: taskIds) }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .todoDataDidChange, object: nil)
        }
    }

    /// 某纪念日全部未删除的关联任务（已完成的历史任务也在内：随纪念日整批走）
    private func aliveLinkedTasks(of anniversaryId: UUID) throws -> [TodoTask] {
        let request = NSFetchRequest<TodoTask>(entityName: "TodoTask")
        request.predicate = NSPredicate(format: "sourceAnniversaryId == %@ AND deletedAt == nil", anniversaryId as CVarArg)
        return try context.fetch(request)
    }

    /// 切换置顶状态
    func togglePin(_ item: Anniversary) async throws {
        try await updateAnniversary(item, isPinned: !item.isPinned)
    }

    // MARK: - 通知广播

    private func notifyDataChange() {
        // 异步派发：避免在 sheet dismiss 同一帧同步触发列表刷新导致主线程卡死。
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .anniversaryDataDidChange, object: nil)
        }
    }
}
