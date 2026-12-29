//
//  TodoRepository.swift
//  Holo
//
//  待办模块数据仓库
//  所有 Core Data 操作均在主线程 viewContext 执行，避免跨线程访问
//

import Foundation
import CoreData
import Combine
import os.log

// MARK: - 通知名称

nonisolated extension Notification.Name {
    /// 待办数据变更通知（新增/编辑/删除任务、清单、文件夹时发送）
    static let todoDataDidChange = Notification.Name("todoDataDidChange")
}

// MARK: - TodoRepository

/// 待办模块数据仓库
/// 使用 @MainActor 保证所有操作在主线程执行
@MainActor
class TodoRepository: ObservableObject {

    private let logger = Logger(subsystem: "com.holo.app", category: "TodoRepository")

    // MARK: - Singleton

    static let shared = TodoRepository()

    // MARK: - Published Properties

    /// 当前活跃的文件夹列表
    @Published var folders: [TodoFolder] = []

    /// 当前活跃的任务列表（未归档、未删除）
    @Published var activeTasks: [TodoTask] = []

    /// 回收站中的任务（已删除）
    @Published var trashedTasks: [TodoTask] = []

    /// 是否已完成初始化（供 UI 判断加载状态）
    @Published private(set) var isReady: Bool = false

    /// 没有关联文件夹的清单
    var unfiledLists: [TodoList] {
        let request = TodoList.fetchRequest()
        request.predicate = NSPredicate(format: "folder == nil AND archived == NO AND deletedAt == nil")
        request.sortDescriptors = [NSSortDescriptor(key: "sortOrder", ascending: true)]
        return DuplicateRowFilter.deduplicatingCopies((try? context.fetch(request)) ?? [])
    }

    /// 全部活跃清单（收件箱 + 各文件夹下），同 id 副本只留一行。
    /// 筛选菜单、清单选择器等列表场景统一走这里：各视图自行 unfiledLists +
    /// flatMap listsArray 拼接会把同 id 副本行拼出重复项（2026-09-10 任务筛选菜单实锤）。
    func allActiveLists() -> [TodoList] {
        var lists = unfiledLists
        lists.append(contentsOf: listsInFolders)
        return DuplicateRowFilter.deduplicatingCopies(lists)
    }

    /// 文件夹下仍在用的清单。已软删的清单（如「删除清单」整批进了回收站）留在原处等恢复，
    /// 但不再参与任何界面与匹配——从关系里读得到，必须按 deletedAt 过滤。
    private var listsInFolders: [TodoList] {
        folders.flatMap { $0.listsArray }.filter { $0.deletedAt == nil }
    }

    // MARK: - Properties

    /// 测试可注入独立上下文；生产单例始终使用 CoreDataStack 的主上下文。
    private let contextOverride: NSManagedObjectContext?

    /// 强提醒开关库（按任务 id 记在本机）。默认全局单例；测试注入独立实例，不碰真实登记。
    private let strongReminderStore: StrongReminderStore

    /// 主上下文（主线程）
    var context: NSManagedObjectContext {
        contextOverride ?? CoreDataStack.shared.viewContext
    }

    // MARK: - Initialization

    /// init 不做任何 I/O 操作，避免阻塞主线程
    /// 所有数据操作延迟到 setup() 中执行
    private init() {
        contextOverride = nil
        strongReminderStore = .shared
    }

    /// 模块内测试入口，避免测试读写真实数据库。
    init(context: NSManagedObjectContext) {
        contextOverride = context
        strongReminderStore = .shared
    }

    /// 同时注入强提醒开关库的测试入口：测试不读写真实的强提醒登记。
    init(context: NSManagedObjectContext, strongReminderStore: StrongReminderStore) {
        contextOverride = context
        self.strongReminderStore = strongReminderStore
    }

    /// 延迟初始化：加载所有数据
    /// 在 Core Data store 就绪后调用（HomeView.task 中）
    func setup() {
        guard !isReady else { return }
        registerCloudSyncRefreshIfNeeded()
        loadFolders()
        loadActiveTasks()
        loadTrashedTasks()
        // 旧优先级 → 轻重缓急两轴 一次性迁移（每设备一次，幂等；东林 2026-10-06 拍板放弃旧优先级体系）
        TaskPriorityMigration.runIfNeeded(in: context)
        isReady = true
    }

    // MARK: - iCloud 远程变更刷新

    /// 新设备上 CloudKit 后台导入晚于首次加载：todoDataDidChange 只在本地写入时发，
    /// 不监听远程变更会让任务列表停在空态。订阅统一中继，防抖后重拉三张列表并广播，
    /// 日程对账引擎等监听方随之自动联动。
    private var cloudSyncObserver: NSObjectProtocol?

    private func registerCloudSyncRefreshIfNeeded() {
        // 测试注入的独立 context 不挂共享 store，不订阅
        guard cloudSyncObserver == nil, contextOverride == nil else { return }
        cloudSyncObserver = CloudImportRelay.shared.addObserver { [weak self] in
            Task { @MainActor in self?.reloadAfterCloudSync() }
        }
    }

    private func reloadAfterCloudSync() {
        loadFolders()
        loadActiveTasks()
        loadTrashedTasks()
        NotificationCenter.default.post(name: .todoDataDidChange, object: nil)
    }

    // MARK: - 数据加载

    /// 加载文件夹列表
    func loadFolders() {
        let request = TodoFolder.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil")
        request.sortDescriptors = [NSSortDescriptor(key: "sortOrder", ascending: true)]

        do {
            folders = DuplicateRowFilter.deduplicatingCopies(try context.fetch(request))
        } catch {
            logger.error("加载文件夹失败：\(error)")
            folders = []
        }
    }

    /// 加载活跃任务列表
    func loadActiveTasks() {
        activeTasks = DuplicateRowFilter.deduplicatingCopies(TodoCompletionCore.fetchActiveTasks(in: context))
    }

    /// 加载回收站中的任务
    func loadTrashedTasks() {
        let request = TodoTask.fetchRequest()
        request.predicate = NSPredicate(format: "deletedFlag == YES")
        request.sortDescriptors = [NSSortDescriptor(key: "deletedAt", ascending: false)]

        do {
            trashedTasks = DuplicateRowFilter.deduplicatingCopies(try context.fetch(request))
        } catch {
            logger.error("加载回收站失败：\(error)")
            trashedTasks = []
        }
    }

    // MARK: - Folder CRUD

    /// 创建文件夹
    @discardableResult
    func createFolder(name: String) throws -> TodoFolder {
        let folder = TodoFolder.create(in: context, name: name)
        try context.save()
        loadFolders()
        notifyDataChange()
        return folder
    }

    /// 更新文件夹
    func updateFolder(_ folder: TodoFolder, name: String? = nil, isExpanded: Bool? = nil) throws {
        if let name = name { folder.name = name }
        if let isExpanded = isExpanded { folder.isExpanded = isExpanded }
        folder.updatedAt = Date()

        try context.save()
        loadFolders()
        notifyDataChange()
    }

    /// 删除文件夹（级联删除所有清单和任务）
    func deleteFolder(_ folder: TodoFolder) throws {
        let taskIds = collectTaskIdsInFolder(folder)
        context.delete(folder)
        try context.save()
        AttachmentFileManager.deleteAttachmentDirectories(for: taskIds)
        loadFolders()
        notifyDataChange()
    }

    /// 更新文件夹排序
    func updateFolderOrder(_ folders: [TodoFolder]) throws {
        for (index, folder) in folders.enumerated() {
            folder.sortOrder = Int16(index)
        }
        try context.save()
        loadFolders()
        notifyDataChange()
    }

    // MARK: - List CRUD

    /// AI 收集任务的清单归属：按名匹配已有清单（精确 > 唯一双向包含）；
    /// 无命中自动创建（一次性清单，做完自动归档退场）。清单是轻资源，
    /// 宁可先归组也不让任务散在「全部」。
    /// 返回 nil 表示没有可用的清单名（调用方落默认位置）。
    @discardableResult
    func matchOrCreateList(named suggested: String) throws -> (list: TodoList, created: Bool)? {
        guard let resolution = TodoListNameResolver.resolve(
            suggested: suggested,
            existingListNames: existingListNamesForResolution()
        ) else { return nil }
        if let hit = matchList(for: resolution) {
            return (hit, false)
        }
        let list = try createList(name: resolution.name, isEphemeral: true)
        return (list, true)
    }

    /// 只读匹配：按名命中已有清单，不落库不创建。
    /// 确认卡预演展示「将放入哪个清单 / 将新建」时用——用户取消前不留副作用。
    func matchList(named suggested: String) -> TodoList? {
        guard let resolution = TodoListNameResolver.resolve(
            suggested: suggested,
            existingListNames: existingListNamesForResolution()
        ) else { return nil }
        return matchList(for: resolution)
    }

    private func existingListNamesForResolution() -> [String] {
        listsInFolders.map(\.name) + unfiledLists.map(\.name)
    }

    private func matchList(for resolution: TodoListNameResolver.Resolution) -> TodoList? {
        guard let matchedName = resolution.matchedExistingName else { return nil }
        let lists = listsInFolders + unfiledLists
        return lists.first(where: { $0.name == matchedName })
    }

    /// 创建清单
    @discardableResult
    func createList(
        name: String,
        folder: TodoFolder? = nil,
        color: String? = nil,
        isEphemeral: Bool = false
    ) throws -> TodoList {
        let list = TodoList.create(in: context, name: name, folder: folder, color: color, isEphemeral: isEphemeral)
        try context.save()
        loadFolders()
        notifyDataChange()
        return list
    }

    /// 更新清单
    func updateList(
        _ list: TodoList,
        name: String? = nil,
        color: String? = nil,
        folder: TodoFolder? = nil,
        isEphemeral: Bool? = nil,
        shouldUpdateFolder: Bool = false
    ) throws {
        if let name = name { list.name = name }
        if let color = color { list.color = color }
        if let isEphemeral = isEphemeral { list.isEphemeral = isEphemeral }
        if shouldUpdateFolder { list.folder = folder }
        list.updatedAt = Date()

        try context.save()
        loadFolders()
        notifyDataChange()
    }

    /// 归档清单
    func archiveList(_ list: TodoList) throws {
        list.archived = true
        list.updatedAt = Date()

        try context.save()
        loadFolders()
        notifyDataChange()
    }

    /// 恢复归档的清单。恢复即转正：手动恢复是「这个清单还要继续用」的明确
    /// 信号，一次性标记一并摘掉，防止恢复后仍无未完成任务、被退场扫描反复收走。
    func unarchiveList(_ list: TodoList) throws {
        list.archived = false
        list.isEphemeral = false
        list.updatedAt = Date()

        try context.save()
        loadFolders()
        notifyDataChange()
    }

    /// 删除清单：清单下所有未在回收站的任务（含已完成、已归档）与清单本体同批软删进回收站，
    /// 30 天内整批恢复（东林 2026-12-22 拍板；替代原来的级联硬删——历史完成记录、回收站里的
    /// 任务会被一并永久删光且提醒不取消，2026-12-22 审计 H-006）。
    /// 任务对清单的归属原样保留，恢复时清单与任务一起回来；已在回收站里的任务保持原批次不动。
    func deleteList(_ list: TodoList) throws {
        let now = Date()
        let tasks = listTasksNotInRecycleBin(list)
        let name = list.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let shortName = name.count > 16 ? String(name.prefix(16)) + "…" : name
        let batch = RecycleBinService.makeSingleItemBatch(
            module: .task,
            summary: String(localized: "删除清单 · \(shortName.isEmpty ? String(localized: "无标题") : shortName)"),
            context: context,
            now: now
        )
        for task in tasks {
            task.deletedFlag = true
            task.markDeleted(batchId: batch.id, at: now)
            task.updatedAt = now
        }
        list.markDeleted(batchId: batch.id, at: now)
        try context.save()

        cancelReminders(taskIDs: tasks.map(\.id))
        loadFolders()
        loadActiveTasks()
        loadTrashedTasks()
        notifyDataChange()
        for task in tasks {
            notifyTaskChange(.deleted, taskId: task.id)
        }
    }

    /// 按任务 id 批量取消待发提醒（删除清单、收回下一期时用）。
    /// 真实通知中心需要系统授权才能验证，测试可覆写本方法记录「对哪些任务发起了取消」。
    func cancelReminders(taskIDs: [UUID]) {
        RecycleBinService.cancelTaskNotifications(taskIds: taskIDs)
    }

    /// 删除清单确认框文案：写明将移除的任务数与其中已完成数（口径与 deleteList 一致，不含已在回收站的）
    func listDeletionConfirmation(for list: TodoList) -> String {
        let tasks = listTasksNotInRecycleBin(list)
        let completedCount = tasks.filter(\.completed).count
        return String(localized: "确定要删除清单「\(list.name)」吗？将移除 \(tasks.count) 个任务（含 \(completedCount) 个已完成），可在回收站恢复。")
    }

    /// 清单下尚未进回收站的任务（含已完成、已归档）
    private func listTasksNotInRecycleBin(_ list: TodoList) -> [TodoTask] {
        (list.tasks?.allObjects as? [TodoTask] ?? []).filter { $0.deletedAt == nil }
    }

    // MARK: - Task CRUD

    /// 创建任务
    @discardableResult
    func createTask(
        title: String,
        description: String? = nil,
        list: TodoList? = nil,
        priority: TaskPriority = .medium,
        importance: TaskImportance = .unknown,
        urgencyMode: TaskUrgencyMode = .auto,
        dueDate: Date? = nil,
        isAllDay: Bool = false,
        reminders: Set<TaskReminder>? = nil,
        checkItemTitles: [String]? = nil,
        sourceThought: Thought? = nil,
        sourceTextSnippet: String? = nil,
        plannedStart: Date? = nil,
        plannedEnd: Date? = nil,
        timeWindow: TaskTimeWindow = .unspecified,
        strongReminder: Bool = false
    ) throws -> TodoTask {
        if plannedStart != nil || plannedEnd != nil {
            // R06（2026-10-04 体检）：非法时段抛可捕获错误——precondition 是进程终止，catch 接不住
            guard let start = plannedStart, let end = plannedEnd,
                  TodoTask.isValidPlannedRange(start, end) else {
                throw TaskInputError.invalidPlannedRange
            }
        }
        let task = TodoTask.create(
            in: context,
            title: title,
            desc: description,
            list: list,
            priority: priority,
            importance: importance,
            urgencyMode: urgencyMode,
            dueDate: dueDate,
            isAllDay: isAllDay,
            reminders: reminders,
            plannedStart: plannedStart,
            plannedEnd: plannedEnd
        )

        // 关联来源想法（想法转任务）
        if let sourceThought = sourceThought {
            task.sourceThought = sourceThought
        }
        // 记录来源文字快照（选中文字转化时，供正文 ✅ 标记反向定位）
        task.sourceTextSnippet = sourceTextSnippet
        // 模糊时段只对带钟点的截止时间有意义（全天任务不参与冲突判定）
        task.timeWindowRaw = (dueDate != nil && !isAllDay) ? timeWindow.rawValue : 0

        // 若创建时已明确开启强提醒，先落库开关再调度，避免后台 Task 抢先排普通推送造成重复提醒
        if strongReminder && StrongReminderScheduler.isPlatformSupported {
            strongReminderStore.setTaskEnabled(task.id, enabled: true)
        }

        // 调度提醒通知（绝对提醒不需要截止日期，scheduleReminder 内部按模式分别处理）
        if let reminders = reminders, !reminders.isEmpty {
            Task {
                if strongReminder && StrongReminderScheduler.isPlatformSupported {
                    StrongReminderScheduler.shared.refreshAuthorizationStatus()
                    if StrongReminderScheduler.shared.authorizationStatus == .notDetermined {
                        await StrongReminderScheduler.shared.requestAuthorization()
                    }
                }
                try? await TodoNotificationService.shared.scheduleReminder(for: task, reminders: Array(reminders))
            }
        }

        // 创建子任务（原子操作，与主任务同一次 save）
        if let checkItemTitles = checkItemTitles {
            for (index, title) in checkItemTitles.enumerated() {
                _ = CheckItem.create(in: context, title: title, task: task, order: Int16(index))
            }
        }

        try context.save()
        loadActiveTasks()
        notifyDataChange()
        notifyTaskChange(.created, taskId: task.id)
        // 产品埋点：任务创建成功（想法转任务可区分来源；不收标题内容）
        HoloProductAnalytics.shared.track(.taskCreated, ["source": sourceThought != nil ? "thought" : "manual"])
        return task
    }

    /// 更新任务时截止日期的保存意图。
    /// 单用 Optional 日期无法区分「没改」和「清空」（nil 二义性），必须显式声明。
    enum TaskDueDateUpdate {
        /// 设置新的截止时间
        case set(Date)
        /// 清空截止时间
        case clear
    }

    /// 更新任务时所属清单的保存意图（与 TaskDueDateUpdate 同构）：
    /// 单用 Optional 清单无法区分「没改」和「移回收件箱」，
    /// 后者会被 nil 语义静默吞掉，任务永远留在原清单。
    enum TaskListUpdate {
        /// 移入指定清单
        case set(TodoList)
        /// 移回收件箱（未归类）
        case clear
    }

    /// 更新任务时计划时间段的保存意图（与 TaskDueDateUpdate 同构，nil 二义性同理）
    enum TaskPlannedTimeUpdate {
        /// 设置计划时间段（起止同一天且开始早于结束）
        case set(start: Date, end: Date)
        /// 清空计划时间段
        case clear
    }

    /// 更新任务
    func updateTask(
        _ task: TodoTask,
        title: String? = nil,
        description: String? = nil,
        status: TaskStatus? = nil,
        priority: TaskPriority? = nil,
        importance: TaskImportance? = nil,
        urgencyMode: TaskUrgencyMode? = nil,
        dueDate: TaskDueDateUpdate? = nil,
        isAllDay: Bool? = nil,
        list: TaskListUpdate? = nil,
        reminders: Set<TaskReminder>? = nil,
        plannedTime: TaskPlannedTimeUpdate? = nil,
        timeWindow: TaskTimeWindow? = nil
    ) throws {
        // R06（2026-10-04 体检）：先验证后变更——旧实现在检查前已改其他字段，
        // 抛错会留下部分修改的对象
        if case .set(let newStart, let newEnd) = plannedTime {
            guard TodoTask.isValidPlannedRange(newStart, newEnd) else {
                throw TaskInputError.invalidPlannedRange
            }
        }
        let previousTitle = task.title
        let previousDesc = task.desc
        let previousStatus = task.taskStatus
        let previousPriority = task.taskPriority
        if let title = title { task.title = title }
        if let description = description { task.desc = description }
        if let status = status { task.taskStatus = status }
        if let priority = priority { task.taskPriority = priority }
        let metadataChanged = task.title != previousTitle
            || task.desc != previousDesc
            || task.taskStatus != previousStatus
            || task.taskPriority != previousPriority
        // 轻重缓急两轴独立：nil = 不修改；unknown/auto 是明确设值（方案 §8.2）。
        // 两轴变化不发 dueDateChanged、不触发提醒重排、不影响完成/延期计数。
        if let importance = importance { task.importance = importance }
        if let urgencyMode = urgencyMode { task.urgencyMode = urgencyMode }
        // 截止时间被改动时，需要把已调度的本地通知挪到新时间，
        // 否则旧通知仍按原时间响、新通知不会建（通知是一次性绑死在固定时间点的）。
        let dueDateChanged = dueDate != nil
        let previousTiming = (task.dueDate, task.isAllDay)
        switch dueDate {
        case .set(let date): task.dueDate = date
        case .clear: task.dueDate = nil
        case nil: break
        }
        if let isAllDay = isAllDay { task.isAllDay = isAllDay }
        // 模糊时段：显式传入才改；截止时刻真的变了（用户手动给了时刻）回到精确钟点。
        // 比对实际值而非参数是否传入：详情页保存会整包回传未改动的日期，不能误清
        if let timeWindow = timeWindow {
            task.timeWindowRaw = timeWindow.rawValue
        } else if previousTiming != (task.dueDate, task.isAllDay) {
            task.timeWindowRaw = 0
        }
        switch list {
        case .set(let targetList): task.list = targetList
        case .clear: task.list = nil
        case nil: break
        }
        switch plannedTime {
        case .set(let start, let end):
            task.plannedStart = start
            task.plannedEnd = end
        case .clear:
            task.plannedStart = nil
            task.plannedEnd = nil
        case nil:
            break
        }

        // 更新提醒
        if let reminders = reminders {
            task.remindersSet = reminders
            // 更新通知
            Task {
                try? await TodoNotificationService.shared.updateReminders(for: task, reminders: Array(reminders))
            }
        }

        task.updatedAt = Date()

        try context.save()
        loadActiveTasks()
        notifyDataChange()
        if dueDateChanged {
            notifyTaskChange(.dueDateChanged, taskId: task.id)
        } else if metadataChanged {
            notifyTaskChange(.updated, taskId: task.id)
        }

        // 截止时间改动后，把已调度的通知挪到新时间：先取消旧的，再按新时间重建。
        // 只改 reminders 时上面已处理；这里覆盖「只改 dueDate 没动 reminders」的情况。
        if dueDateChanged, !task.completed, task.deletedAt == nil, !task.archived, task.hasReminders {
            Task {
                await TodoNotificationService.shared.cancelReminders(for: task)
                try? await TodoNotificationService.shared.scheduleReminder(
                    for: task, reminders: task.remindersArray
                )
            }
        }
    }

    /// 主任务标记完成时，级联勾上所有未完成子任务。
    /// 「已完成任务 ⇒ 子任务全部完成」是展示与统计共同依赖的不变式；
    /// 取消完成则保留子任务勾选（重开任务时已做步骤的进度仍在）。
    private func checkOffAllItems(of task: TodoTask) {
        let items = task.checkItems?.allObjects as? [CheckItem] ?? []
        for item in items where !item.isChecked {
            item.isChecked = true
        }
    }

    /// 切换任务完成状态：未完成 → 完成（重复任务生成下一期）；已完成 → 取消完成（重复任务收回下一期）
    @discardableResult
    func toggleTaskCompletion(_ task: TodoTask) throws -> Bool {
        if task.completed {
            try uncomplete(task)
            notifyTaskChange(.completionReverted, taskId: task.id)
            return false
        }
        _ = try completeTask(task)
        return true
    }

    /// 完成任务（统一完成入口）：重复任务生成下一期并接力下一期提醒，普通任务直接完成；
    /// 是否重复由 TodoCompletionCore 分流，调用方不需要、也不应该自己判断 repeatRule
    /// （2026-12-22 审计 H-007：此前判断散在调用方，7 个旁路入口漏判，重复任务完成一次就断掉）。
    /// - Returns: 是否生成了下一期；任务本已完成时不做任何动作，返回 false
    @discardableResult
    func completeTask(_ task: TodoTask) throws -> Bool {
        guard !task.completed else { return false }
        let next = try TodoCompletionCore.complete(task, in: context, sourceSurface: "app.repository")
        HoloProductAnalytics.shared.track(.taskCompleted)
        loadActiveTasks()
        notifyDataChange()
        notifyTaskChange(.completed, taskId: task.id)

        // 取消当前任务的通知，为新任务接力提醒
        TodoNotificationService.shared.removeReminders(for: task)
        if let next {
            inheritStrongReminder(from: task, to: next)
            rescheduleRemindersIfNeeded(for: next)
        }
        NotificationCenter.default.post(name: Notification.Name("HoloAILifeDataMutated"), object: nil)
        return next != nil
    }

    /// 取消完成任务（统一完成入口）：重复任务收回规则与下一期
    func uncompleteTask(_ task: TodoTask) throws {
        try uncomplete(task)
    }

    /// 记录任务实际用时（分钟）：完成带时间段任务时可选确认，供计划 vs 实际对比
    func setActualDuration(_ task: TodoTask, minutes: Int?) throws {
        task.actualDurationMinutes = minutes.map { NSNumber(value: max(0, $0)) }
        task.updatedAt = Date()
        try context.save()
        notifyDataChange()
    }

    // MARK: - 全局完成撤回

    /// 完成撤回流程已上移到 HoloTaskCompletionCoordinator（动效融合 G1 完成契约）：
    /// 本仓库只保留 completeTask / toggleTaskCompletion 等原子操作。

    /// 完成重复任务并生成下一个实例（已带重复判断的旧调用方入口；与 completeTask 同一条路）
    /// - Parameter task: 要完成的重复任务
    /// - Returns: 是否生成了下一个任务实例
    @discardableResult
    func completeRepeatingTask(_ task: TodoTask) throws -> Bool {
        try completeTask(task)
    }

    /// 软删除任务（进入回收站）
    /// 单条删除建批次（东林 2026-09-06 拍板：保留 30 天、可自助恢复），与模块清空共用回收站链路。
    func deleteTask(_ task: TodoTask) throws {
        let title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let shortTitle = title.count > 16 ? String(title.prefix(16)) + "…" : title
        let batch = RecycleBinService.makeSingleItemBatch(
            module: .task,
            summary: String(localized: "删除任务 · \(shortTitle.isEmpty ? String(localized: "无标题") : shortTitle)"),
            context: context
        )
        task.deletedFlag = true
        task.markDeleted(batchId: batch.id)
        task.updatedAt = Date()

        try context.save()
        loadActiveTasks()
        loadTrashedTasks()
        notifyDataChange()
        notifyTaskChange(.deleted, taskId: task.id)

        TodoNotificationService.shared.removeReminders(for: task)
        NotificationCenter.default.post(
            name: Notification.Name("HoloAILifeDataSourceInvalidated"),
            object: nil,
            userInfo: ["sourceID": task.id.uuidString]
        )
    }

    /// 恢复任务（从回收站）
    func restoreTask(_ task: TodoTask) throws {
        task.deletedFlag = false
        task.clearDeletedMark()
        task.updatedAt = Date()

        try context.save()
        loadActiveTasks()
        loadTrashedTasks()
        notifyDataChange()

        rescheduleRemindersIfNeeded(for: task)
    }

    /// 永久删除任务
    func permanentlyDeleteTask(_ task: TodoTask) throws {
        let taskId = task.id
        TodoNotificationService.shared.removeReminders(for: task)
        deleteAllAttachmentFiles(for: task)
        context.delete(task)
        try context.save()
        loadActiveTasks()
        loadTrashedTasks()
        notifyDataChange(taskId: taskId)
    }

    /// 归档任务
    func archiveTask(_ task: TodoTask) throws {
        task.archived = true
        task.updatedAt = Date()

        try context.save()
        loadActiveTasks()
        notifyDataChange()
        notifyTaskChange(.archived, taskId: task.id)

        TodoNotificationService.shared.removeReminders(for: task)
    }

    /// 取消归档任务
    func unarchiveTask(_ task: TodoTask) throws {
        task.archived = false
        task.updatedAt = Date()

        try context.save()
        loadActiveTasks()
        notifyDataChange()

        rescheduleRemindersIfNeeded(for: task)
    }

    // MARK: - Reminder Helpers

    /// 取消完成的共用落库与副作用（toggleTaskCompletion / uncompleteTask 共用）
    private func uncomplete(_ task: TodoTask) throws {
        let wasCompleted = task.completed
        let removedNextID = try TodoCompletionCore.uncomplete(task, in: context)
        if wasCompleted { HoloProductAnalytics.shared.track(.taskReopened) }
        loadActiveTasks()
        notifyDataChange()

        rescheduleRemindersIfNeeded(for: task)
        // 重复任务收回了下一期：下一期已排的提醒与强提醒登记一并撤掉
        if let removedNextID {
            cancelReminders(taskIDs: [removedNextID])
            strongReminderStore.setTaskEnabled(removedNextID, enabled: false)
        }
    }

    /// 下一期接力当前期的强提醒开关：强提醒按任务 id 记在本机，新 id 不重新登记下一期就不会响
    private func inheritStrongReminder(from task: TodoTask, to next: TodoTask) {
        guard StrongReminderScheduler.isPlatformSupported,
              strongReminderStore.isTaskEnabled(task.id) else { return }
        strongReminderStore.setTaskEnabled(next.id, enabled: true)
    }

    /// 任务恢复活跃状态时，重新调度提醒
    /// （绝对提醒不需要截止日期；相对提醒需有截止日期才有效，scheduleReminder 内部会跳过无效项）
    func rescheduleRemindersIfNeeded(for task: TodoTask) {
        guard !task.completed, task.deletedAt == nil, !task.archived,
              task.hasReminders else { return }
        Task {
            try? await TodoNotificationService.shared.scheduleReminder(
                for: task, reminders: task.remindersArray
            )
        }
    }

    /// 加载已归档任务
    func loadArchivedTasks() -> [TodoTask] {
        let request = TodoTask.fetchRequest()
        request.predicate = NSPredicate(format: "archived == YES AND deletedAt == nil")
        request.sortDescriptors = [NSSortDescriptor(key: "updatedAt", ascending: false)]

        do {
            return DuplicateRowFilter.deduplicatingCopies(try context.fetch(request))
        } catch {
            Logger(subsystem: "com.holo.app", category: "TodoRepository").error("加载已归档任务失败：\(error)")
            return []
        }
    }

    /// 加载已归档清单
    func loadArchivedLists() -> [TodoList] {
        let request = TodoList.fetchRequest()
        request.predicate = NSPredicate(format: "archived == YES AND deletedAt == nil")
        request.sortDescriptors = [NSSortDescriptor(key: "updatedAt", ascending: false)]

        do {
            return DuplicateRowFilter.deduplicatingCopies(try context.fetch(request))
        } catch {
            logger.error("加载归档清单失败：\(error)")
            return []
        }
    }

    // MARK: - CheckItem CRUD

    /// 添加子任务
    @discardableResult
    func addCheckItem(title: String, to task: TodoTask, order: Int16) throws -> CheckItem {
        let item = CheckItem.create(in: context, title: title, task: task, order: order)
        do {
            try context.save()
        } catch {
            // 本次未保存的新条目不留在关系中，重试不重复；保留别处的未保存编辑。
            item.task = nil
            context.delete(item)
            throw error
        }
        loadActiveTasks()
        notifyDataChange()
        return item
    }

    /// 切换子任务状态
    func toggleCheckItem(_ item: CheckItem) throws {
        let oldChecked = item.isChecked
        let oldWaiting = item.isWaiting
        let oldNote = item.waitNote
        let oldReviewDate = item.reviewRemindAt
        let task = item.task
        let oldUpdatedAt = task?.updatedAt
        item.isChecked.toggle()
        // 勾掉即完成：等待态随动清空并撤等待提醒（等待与完成互斥）
        if item.isChecked {
            item.isWaiting = false
            item.waitNote = nil
            item.reviewRemindAt = nil
        }
        item.task?.updatedAt = Date()
        do {
            try context.save()
        } catch {
            item.isChecked = oldChecked
            item.isWaiting = oldWaiting
            item.waitNote = oldNote
            item.reviewRemindAt = oldReviewDate
            if let oldUpdatedAt { task?.updatedAt = oldUpdatedAt }
            throw error
        }
        if item.isChecked, let taskID = task?.id {
            TodoNotificationService.shared.cancelCheckItemWaitingReminder(taskID: taskID, itemID: item.id)
        }
        loadActiveTasks()
        notifyDataChange()
    }

    // MARK: - 拆解落库与等待态（2026-10-11 拆开瘦身）

    /// 「拆成几步」确认后批量落库：序号接续既有子任务，原子保存
    @discardableResult
    func addSplitSteps(_ drafts: [TaskSplitStepDraft], to task: TodoTask) throws -> [CheckItem] {
        let existingMaxOrder = Int16((task.checkItems?.allObjects as? [CheckItem] ?? []).map(\.order).max() ?? -1)
        var items: [CheckItem] = []
        for (offset, draft) in drafts.enumerated() {
            items.append(CheckItem.create(
                in: context,
                title: draft.title,
                task: task,
                order: existingMaxOrder + 1 + Int16(offset),
                isWaiting: draft.isWaiting,
                waitNote: draft.isWaiting && !draft.waitNote.isEmpty ? draft.waitNote : nil,
                waitHints: draft.waitHints
            ))
        }
        guard !items.isEmpty else { return [] }
        task.updatedAt = Date()
        try context.save()
        loadActiveTasks()
        notifyDataChange()
        return items
    }

    /// 标记等待（note 可空；remindAt 非 nil 时排程本地提醒）
    func setCheckItemWaiting(_ item: CheckItem, note: String, remindAt: Date?) throws {
        item.isWaiting = true
        item.waitNote = note.isEmpty ? nil : note
        item.isChecked = false
        item.reviewRemindAt = remindAt
        item.task?.updatedAt = Date()
        try context.save()
        loadActiveTasks()
        notifyDataChange()
        if let remindAt, let taskID = item.task?.id {
            Task {
                await TodoNotificationService.shared.scheduleCheckItemWaitingReminder(
                    taskID: taskID, itemID: item.id, fireAt: remindAt, note: note
                )
            }
        } else if let taskID = item.task?.id {
            TodoNotificationService.shared.cancelCheckItemWaitingReminder(taskID: taskID, itemID: item.id)
        }
    }

    /// 等到了，接着做（清等待标记与提醒）
    func resumeCheckItem(_ item: CheckItem) throws {
        item.isWaiting = false
        item.waitNote = nil
        item.reviewRemindAt = nil
        item.task?.updatedAt = Date()
        try context.save()
        loadActiveTasks()
        notifyDataChange()
        if let taskID = item.task?.id {
            TodoNotificationService.shared.cancelCheckItemWaitingReminder(taskID: taskID, itemID: item.id)
        }
    }

    /// 删除子任务
    func deleteCheckItem(_ item: CheckItem) throws {
        let task = item.task
        task?.removeCheckItems(item)
        task?.updatedAt = Date()
        context.delete(item)
        context.processPendingChanges()
        try context.save()
        loadActiveTasks()
        notifyDataChange()
    }

    /// 更新子任务标题
    func updateCheckItemTitle(_ item: CheckItem, newTitle: String) throws {
        item.title = newTitle
        try context.save()
        notifyDataChange()
    }

    /// 更新子任务顺序
    func updateCheckItemOrder(_ items: [CheckItem]) throws {
        for (index, item) in items.enumerated() {
            item.order = Int16(index)
        }
        try context.save()
        notifyDataChange()
    }

    // MARK: - RepeatRule CRUD

    /// 创建重复规则
    /// - Parameter untilCount: 结束条件「重复 N 次」的 N（含当前期在内共出现多少期）；nil 表示不按次数结束
    @discardableResult
    func createRepeatRule(
        type: RepeatType,
        for task: TodoTask,
        weekdays: [Weekday]? = nil,
        interval: Int = 1,
        monthDay: Int? = nil,
        untilDate: Date? = nil,
        untilCount: Int? = nil
    ) throws -> RepeatRule {
        // R05（2026-10-04 体检）：写入入口统一验证——手动 UI 有界，此为兜底；
        // AI/导入入口已在建任务前整单验证。非法即抛，不产生半成品规则。
        try RepeatRuleContract.validatedInterval(interval)
        switch type {
        case .weekly, .custom:
            try RepeatRuleContract.validatedWeekdays(weekdays ?? [])
        case .daily, .monthly, .yearly:
            break
        }
        if let monthDay {
            try RepeatRuleContract.validatedMonthDay(monthDay)
        }
        if let untilCount {
            try RepeatRuleContract.validatedUntilCount(untilCount)
        }
        let rule = RepeatRule.create(in: context, type: type, task: task)

        if let weekdays = weekdays {
            rule.weekdaysArray = weekdays
        }
        rule.repeatInterval = interval
        if let monthDay = monthDay {
            rule.monthDay = Int16(monthDay)
        }
        rule.untilDate = untilDate
        if let untilCount {
            rule.untilCount = Int16(untilCount)
        }

        task.repeatRule = rule
        try context.save()
        notifyDataChange()
        return rule
    }

    /// 删除重复规则
    func deleteRepeatRule(_ rule: RepeatRule) throws {
        let task = rule.task
        task?.repeatRule = nil
        context.delete(rule)
        try context.save()
        notifyDataChange()
    }

    /// 更新重复规则的每月参数
    func updateRepeatRuleMonthlyParams(
        _ rule: RepeatRule,
        monthDay: Int? = nil,
        monthWeekOrdinal: Int? = nil,
        monthWeekday: Weekday? = nil,
        untilCount: Int? = nil
    ) throws {
        // R05：变更前统一验证，非法即抛不改对象
        if let monthDay = monthDay {
            try RepeatRuleContract.validatedMonthDay(monthDay)
        }
        if let monthWeekOrdinal = monthWeekOrdinal {
            try RepeatRuleContract.validatedMonthWeekOrdinal(monthWeekOrdinal)
        }
        if let untilCount = untilCount {
            try RepeatRuleContract.validatedUntilCount(untilCount)
        }
        if let monthDay = monthDay {
            rule.monthDay = Int16(monthDay)
        }
        if let monthWeekOrdinal = monthWeekOrdinal {
            rule.monthWeekOrdinal = Int16(monthWeekOrdinal)
        }
        if let monthWeekday = monthWeekday {
            rule.monthWeekday = monthWeekday.rawValue.description
        }
        if let untilCount = untilCount {
            rule.untilCount = Int16(untilCount)
        }
        try context.save()
        notifyDataChange()
    }

    // MARK: - Query Methods

    /// 通过 ID 查找任务（同 id 多行副本时取物理行号最小的规范行，方案 §7.3/§8.2：
    /// 写入口按 UUID 获取同一规范副本，避免写进云端大行号副本）
    func findTask(by id: UUID) -> TodoTask? {
        let request = TodoTask.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@ AND deletedAt == nil", id as CVarArg)
        guard let rows = try? context.fetch(request), !rows.isEmpty else { return nil }
        guard rows.count > 1 else { return rows[0] }
        return rows.min { DuplicateRowFilter.physicalRowNumber($0) < DuplicateRowFilter.physicalRowNumber($1) }
    }

    /// 轻重缓急直接操作（方案 §8.2）：按 UUID 重新获取规范副本验证可用后，
    /// 一次保存两轴并走既有变更通知；nil 轴保持不变。
    /// 只发送任务数据变化，不触发截止变化/提醒重排/完成或延期计数。
    func updateTaskClassification(
        taskID: UUID,
        importance: TaskImportance?,
        urgencyMode: TaskUrgencyMode?
    ) throws {
        guard let task = findTask(by: taskID) else {
            throw TaskInputError.taskNotFound
        }
        try updateTask(task, importance: importance, urgencyMode: urgencyMode)
    }

    /// 标记任务的 AI 确认流程来源（对账用，与 Transaction.aiSourceMessageId 同构）
    func markTaskAISource(taskId: UUID, messageId: String?, itemId: String?) {
        guard let task = findTask(by: taskId) else { return }
        task.aiSourceMessageId = messageId
        task.aiSourceItemId = itemId
        try? context.save()
    }

    /// 按方案卡条目创建任务：真实写入 aiSource 来源字段，同来源键幂等（今日看板 Matter 化方案 §8.2）。
    /// 幂等键 = aiSourceMessageId + aiSourceItemId；命中即返回既有任务，不产生副本。
    /// 任务落库成功才算成功；失败抛错由调用方回报真实回执。
    @discardableResult
    func createContextPlanTask(
        creation: HoloContextPlanTaskCreation,
        sourceMessageID: UUID
    ) throws -> TodoTask {
        let messageId = sourceMessageID.uuidString
        // 幂等：同来源键已有活任务 → 直接复用。
        if let existing = findTaskByAISource(messageId: messageId, itemId: creation.itemID),
           existing.deletedAt == nil {
            return existing
        }
        let task = try createTask(
            title: creation.title,
            description: creation.note,
            dueDate: creation.dueDate
        )
        task.aiSourceMessageId = messageId
        task.aiSourceItemId = creation.itemID
        try context.save()
        return task
    }

    /// 按 AI 确认流程来源查找任务（对账：确认中途被杀时实体已建但消息仍停在 confirming）
    func findTaskByAISource(messageId: String, itemId: String) -> TodoTask? {
        let request = TodoTask.fetchRequest()
        request.predicate = NSPredicate(
            format: "aiSourceMessageId == %@ AND aiSourceItemId == %@",
            messageId, itemId
        )
        request.fetchLimit = 1
        return (try? context.fetch(request).first) ?? nil
    }

    /// 通过 ID 查找清单
    func findList(by id: UUID) -> TodoList? {
        let request = TodoList.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@ AND deletedAt == nil", id as CVarArg)
        request.fetchLimit = 1
        return (try? context.fetch(request).first) ?? nil
    }

    /// 通过 ID 查找文件夹
    func findFolder(by id: UUID) -> TodoFolder? {
        let request = TodoFolder.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        return (try? context.fetch(request).first) ?? nil
    }

    /// 获取指定清单的任务列表
    func getTasks(for list: TodoList) -> [TodoTask] {
        let request = TodoTask.fetchRequest()
        request.predicate = NSPredicate(
            format: "list == %@ AND deletedAt == nil AND archived == NO",
            list as CVarArg
        )
        request.sortDescriptors = [
            NSSortDescriptor(key: "completed", ascending: true),
            NSSortDescriptor(key: "priority", ascending: false)
        ]
        return DuplicateRowFilter.deduplicatingCopies((try? context.fetch(request)) ?? [])
    }

    /// 获取今天的任务
    func getTodayTasks() -> [TodoTask] {
        DuplicateRowFilter.deduplicatingCopies(TodoCompletionCore.getTodayTasks(in: context))
    }

    /// 获取已过期的任务
    func getOverdueTasks() -> [TodoTask] {
        DuplicateRowFilter.deduplicatingCopies(TodoCompletionCore.getOverdueTasks(in: context))
    }

    /// 获取指定优先级的任务
    func getTasks(priority: TaskPriority) -> [TodoTask] {
        let request = TodoTask.fetchRequest()
        request.predicate = NSPredicate(
            format: "deletedAt == nil AND archived == NO AND priority == %@",
            NSNumber(value: priority.rawValue)
        )
        return DuplicateRowFilter.deduplicatingCopies((try? context.fetch(request)) ?? [])
    }

    /// 搜索任务（按标题、描述、清单名）
    func searchTasks(keyword: String) -> [TodoTask] {
        let request = TodoTask.fetchRequest()
        request.predicate = NSPredicate(
            format: "(deletedAt == nil AND archived == NO) AND (title CONTAINS[cd] %@ OR desc CONTAINS[cd] %@ OR list.name CONTAINS[cd] %@)",
            keyword, keyword, keyword
        )
        request.sortDescriptors = [
            NSSortDescriptor(key: "completed", ascending: true),
            NSSortDescriptor(key: "priority", ascending: false),
            NSSortDescriptor(key: "updatedAt", ascending: false)
        ]
        return DuplicateRowFilter.deduplicatingCopies((try? context.fetch(request)) ?? [])
    }

    /// 获取回收站中的任务
    func getTrashedTasks() -> [TodoTask] {
        let request = TodoTask.fetchRequest()
        request.predicate = NSPredicate(format: "deletedFlag == YES")
        request.sortDescriptors = [NSSortDescriptor(key: "deletedAt", ascending: false)]
        return DuplicateRowFilter.deduplicatingCopies((try? context.fetch(request)) ?? [])
    }

    /// 清空回收站（永久删除所有已删除任务）
    func clearTrash() throws {
        let trashed = getTrashedTasks()
        let taskIds = trashed.map { $0.id }
        for task in trashed {
            context.delete(task)
        }
        try context.save()
        AttachmentFileManager.deleteAttachmentDirectories(for: taskIds)
        loadTrashedTasks()
        notifyDataChange()
    }


    // MARK: - Notifications

    /// 发送数据变更通知
    func notifyDataChange(taskId: UUID? = nil) {
        // 一次性清单退场统一收口：所有本地写入与云端同步刷新都经过这里，
        // 顺带扫描一遍做完的一次性清单（详见 reconcileEphemeralLists）
        if reconcileEphemeralLists() > 0 {
            loadFolders()
        }
        NotificationCenter.default.post(
            name: .todoDataDidChange,
            object: taskId
        )
    }

    // MARK: - 一次性清单自动退场

    /// 一次性清单（AI 归组/事项推进自动创建）退场扫描：清单内已无未完成任务
    /// （未删除、未归档、未完成）即自动归档。幂等；归档管理页可恢复，恢复即
    /// 转长期（unarchiveList），不会被反复收走。
    ///
    /// 新建 10 分钟内的清单不收：AI 归组是「先建空清单、随后建任务」两步，
    /// 不留窗口会把刚建的清单立即收走。
    @discardableResult
    func reconcileEphemeralLists(now: Date = Date()) -> Int {
        let request = TodoList.fetchRequest()
        let graceCutoff = now.addingTimeInterval(-600)
        request.predicate = NSPredicate(
            format: "isEphemeral == YES AND archived == NO AND deletedAt == nil AND createdAt < %@",
            graceCutoff as CVarArg
        )
        let candidates = (try? context.fetch(request)) ?? []
        var retired = 0
        for list in candidates where !list.hasIncompleteTasks {
            list.archived = true
            list.updatedAt = now
            retired += 1
        }
        guard retired > 0 else { return 0 }
        do {
            try context.save()
            logger.log("一次性清单自动归档 \(retired) 个（做完的一次性清单退场）")
        } catch {
            context.rollback()
            logger.error("一次性清单自动归档失败：\(error.localizedDescription)")
            return 0
        }
        return retired
    }

    /// 类型化任务变更（Matter 关联实体联动用；object 携带 HoloTaskChange，禁止 nil 反猜）。
    func notifyTaskChange(_ changeKind: HoloTaskChangeKind, taskId: UUID) {
        let change = HoloTaskChange(taskID: taskId, changeKind: changeKind, changedAt: Date())
        NotificationCenter.default.post(name: .holoTaskChange, object: change)
    }

    // MARK: - Attachment Helpers

    /// 收集清单内所有任务的 ID（用于 deleteFolder 前收集附件目录）
    private func collectTaskIdsInList(_ list: TodoList) -> [UUID] {
        (list.tasks?.allObjects as? [TodoTask] ?? []).map { $0.id }
    }

    /// 收集文件夹内所有任务的 ID（用于 deleteFolder 前收集附件目录）
    private func collectTaskIdsInFolder(_ folder: TodoFolder) -> [UUID] {
        let lists = folder.lists?.allObjects as? [TodoList] ?? []
        return lists.flatMap { collectTaskIdsInList($0) }
    }
}

// MARK: - 清单名归属判定（纯逻辑，可测试）

/// AI 建任务的清单归属判定：名字清理 → 匹配已有（精确 > 唯一双向包含）→ 未命中新建。
/// 「该不该归清单」由提示词侧的 AI 判断（填 listName 才走这里），这里只管「归到哪个」。
nonisolated enum TodoListNameResolver {

    struct Resolution: Equatable {
        /// 清理后可用于新建的清单名
        let name: String
        /// 命中的已有清单名；nil 表示新建
        let matchedExistingName: String?
    }

    /// 与合并主任务标题同限：清单名超长说明 AI 没提炼好主题，截断保底
    static let maxNameLength = 16

    static func clean(_ raw: String) -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "「」『』\"“”'’"))
        return String(name.prefix(maxNameLength))
    }

    /// 清完为空返回 nil（调用方落默认位置）；多命中视为主题不明确，按 AI 给的名字新建
    static func resolve(suggested: String, existingListNames: [String]) -> Resolution? {
        let name = clean(suggested)
        guard !name.isEmpty else { return nil }
        if existingListNames.contains(name) {
            return Resolution(name: name, matchedExistingName: name)
        }
        let fuzzy = existingListNames.filter { $0.contains(name) || name.contains($0) }
        if fuzzy.count == 1 {
            return Resolution(name: name, matchedExistingName: fuzzy[0])
        }
        return Resolution(name: name, matchedExistingName: nil)
    }
}

// MARK: - Aggregation Types

struct DailyTaskCount: Codable, Equatable {
    let date: Date
    let completedCount: Int
}

struct TaskPeriodStats: Codable, Equatable {
    let completedInPeriod: Int
    let dueInPeriod: Int
    let overdueInPeriod: Int
    let completionRate: Double
    let highPriorityCompletionRate: Double?
    let createdInPeriod: Int
    let carriedOverBacklogCount: Int
    let activeBacklogCount: Int
}
