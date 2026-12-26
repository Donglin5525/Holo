//
//  ThoughtRepository.swift
//  Holo
//
//  观点模块 - 数据仓储层
//  负责 Thought 实体的增删改查操作
//

import Foundation
import CoreData
import os.log

// MARK: - Notification Names

nonisolated extension Notification.Name {
    /// 观点数据变更通知（新增/编辑/删除想法时发送）
    static let thoughtDataDidChange = Notification.Name("thoughtDataDidChange")
    /// 请求观点列表按标签筛选（编辑器内「查看标签」，object 为标签路径 String）
    static let thoughtRequestTagFilter = Notification.Name("thoughtRequestTagFilter")
    /// 请求关闭想法编辑器 fullScreenCover（详情页跳转 AI 后通知列表层关闭 cover）
    static let holoRequestCloseThoughtEditor = Notification.Name("holoRequestCloseThoughtEditor")
    /// AI 主题归类落库回执（P1 §3.2 归入回执；object 为 [thoughtId: UUID, topicTitle: String]）
    static let thoughtTopicLinkDidCommit = Notification.Name("thoughtTopicLinkDidCommit")
}

/// 观点数据仓储
class ThoughtRepository {

    // MARK: - Properties

    private(set) var context: NSManagedObjectContext
    private let logger = Logger(subsystem: "com.holo.app", category: "ThoughtRepository")

    // MARK: - UserDefaults Keys

    private static let backfillFlagKey = "hasBackfilledTagAssignments"

    // MARK: - Initialization

    /// 初始化方法
    /// - Parameter context: NSManagedObjectContext，默认使用主上下文
    init(context: NSManagedObjectContext = CoreDataStack.shared.viewContext) {
        self.context = context
    }

    // MARK: - 同步副本免疫

    /// 同 id 副本只保留物理行号最小的一行（迁移事故的云端全量副本行号更大），
    /// 保持 fetch 排序。列表/统计以 id 为身份键，重复行会双份展示、双份计数；
    /// 修复器合并完成前读路径必须先免疫（与 HabitRepository.deduplicatingCopies 同范式）。
    static func deduplicatingCopies(_ rows: [Thought]) -> [Thought] {
        guard rows.count > 1 else { return rows }
        // 快速路径：绝大多数情况不存在重复 id，避免为 30,000 行逐个构造 objectID URI 字符串
        var seen = Set<UUID>()
        seen.reserveCapacity(rows.count)
        var hasDuplicate = false
        for row in rows {
            if !seen.insert(row.id).inserted {
                hasDuplicate = true
                break
            }
        }
        guard hasDuplicate else { return rows }

        var survivorById: [UUID: Thought] = [:]
        survivorById.reserveCapacity(rows.count)
        for row in rows {
            guard let existing = survivorById[row.id] else {
                survivorById[row.id] = row
                continue
            }
            if physicalRowNumber(row) < physicalRowNumber(existing) {
                survivorById[row.id] = row
            }
        }
        return rows.filter { survivorById[$0.id] === $0 }
    }

    /// 物理行号取自 objectID（SQLite 持久化 URI 末尾格式为 "p12345"，去掉前缀 "p" 解析真实 Z_PK）
    static func physicalRowNumber(_ row: NSManagedObject) -> Int {
        physicalRowNumber(row.objectID)
    }

    nonisolated static func physicalRowNumber(_ objectID: NSManagedObjectID) -> Int {
        let component = objectID.uriRepresentation().lastPathComponent
        if component.hasPrefix("p"), let pk = Int(component.dropFirst()) {
            return pk
        }
        return Int(component) ?? Int.max
    }

    // MARK: - Fetch Operations

    /// 分页读取结果：追踪已消费的原始 SQLite 行偏移与是否真有后续记录，
    /// 彻底解决同 ID 同步副本导致「去重后少于 pageSize 而误判到达末尾」的问题。
    struct ThoughtPageBatch {
        let items: [Thought]
        let nextRawOffset: Int
        let hasMore: Bool
    }

    /// 统一生成带稳定二级排序键（id）的排序描述符，防止同时间戳记录跨页漂移。
    static func stableSortDescriptors(for sortBy: ThoughtSortOption) -> [NSSortDescriptor] {
        let primary: NSSortDescriptor
        switch sortBy {
        case .createdAtDescending:
            primary = NSSortDescriptor(key: "createdAt", ascending: false)
        case .createdAtAscending:
            primary = NSSortDescriptor(key: "createdAt", ascending: true)
        case .updatedAtDescending:
            primary = NSSortDescriptor(key: "updatedAt", ascending: false)
        case .mood:
            primary = NSSortDescriptor(key: "mood", ascending: true)
        }
        return [primary, NSSortDescriptor(key: "id", ascending: true)]
    }

    /// 获取所有想法
    /// - Parameters:
    ///   - limit: 数量限制，nil 表示无限制
    ///   - offset: 偏移量
    ///   - sortBy: 排序方式
    /// - Returns: Thought 数组
    func fetchAll(
        limit: Int? = nil,
        offset: Int = 0,
        sortBy: ThoughtSortOption = .createdAtDescending
    ) throws -> [Thought] {
        let request = Thought.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil AND isArchived == NO")
        request.sortDescriptors = Self.stableSortDescriptors(for: sortBy)

        // 设置分页与批处理大小（未传 limit 时避免一次性把万级行全部实例化进内存）
        if let limit = limit {
            request.fetchLimit = limit
        } else {
            request.fetchBatchSize = 60
        }
        request.fetchOffset = offset

        return Self.deduplicatingCopies(try context.fetch(request))
    }

    /// 免疫同步副本的稳定分页查询：
    /// - 按原始行偏移 `rawOffset` 推进，不会因去重丢弃副本而错位；
    /// - 页内或跨页出现同 ID 副本时自动继续向后补齐至 `limit` 条唯一记录，并用前瞻 1 行精确判定 `hasMore`；
    /// - `seenIDs` 由调用方传入已加载的唯一 ID 集合，防止跨页重复展示副本。
    func fetchPage(
        limit: Int,
        rawOffset: Int = 0,
        sortBy: ThoughtSortOption = .createdAtDescending,
        seenIDs: Set<UUID> = []
    ) throws -> ThoughtPageBatch {
        guard limit > 0 else {
            return ThoughtPageBatch(items: [], nextRawOffset: rawOffset, hasMore: false)
        }

        var collected: [Thought] = []
        collected.reserveCapacity(limit)
        var knownIDs = seenIDs
        var cursor = max(0, rawOffset)
        var reachedEnd = false
        let sortDescriptors = Self.stableSortDescriptors(for: sortBy)

        while collected.count < limit {
            let remaining = limit - collected.count
            // 多取 1 行用于精确判断后面是否还有数据，同时预留副本缓冲
            let fetchCount = remaining + 1
            let request = Thought.fetchRequest()
            request.predicate = NSPredicate(format: "deletedAt == nil AND isArchived == NO")
            request.sortDescriptors = sortDescriptors
            request.fetchOffset = cursor
            request.fetchLimit = fetchCount

            let rawRows = try context.fetch(request)
            if rawRows.isEmpty {
                reachedEnd = true
                break
            }

            // 对本批原始行按同 ID 最小物理行号预选胜出者（页内副本取物理行号最小的）
            var survivorByID: [UUID: Thought] = [:]
            for row in rawRows {
                if let existing = survivorByID[row.id] {
                    if Self.physicalRowNumber(row) < Self.physicalRowNumber(existing) {
                        survivorByID[row.id] = row
                    }
                } else {
                    survivorByID[row.id] = row
                }
            }

            var consumedInBatch = 0
            for row in rawRows {
                if collected.count >= limit {
                    // 已经凑齐目标数量，当前行属于下一页（用作 hasMore 证明），不消费
                    break
                }
                consumedInBatch += 1
                if knownIDs.insert(row.id).inserted, let survivor = survivorByID[row.id] {
                    collected.append(survivor)
                }
            }
            cursor += consumedInBatch

            if rawRows.count < fetchCount && consumedInBatch == rawRows.count {
                reachedEnd = true
                break
            }
            if consumedInBatch == 0 {
                // 已凑齐 limit 且 rawRows 中还有未消费行
                break
            }
        }

        return ThoughtPageBatch(
            items: collected,
            nextRawOffset: cursor,
            hasMore: !reachedEnd
        )
    }

    /// 批量按 ID 水合托管对象并严格保持输入顺序（分页展示与后台搜索结果水合共用）。
    /// 自动去重同步副本并过滤已软删对象；非归档模式下同时过滤已归档对象。
    func fetchByIDsOrdered(_ ids: [UUID], includeArchived: Bool = false) throws -> [Thought] {
        guard !ids.isEmpty else { return [] }
        let request = Thought.fetchRequest()
        if includeArchived {
            request.predicate = NSPredicate(format: "id IN %@ AND deletedAt == nil", ids)
        } else {
            request.predicate = NSPredicate(format: "id IN %@ AND deletedAt == nil AND isArchived == NO", ids)
        }
        let fetched = Self.deduplicatingCopies(try context.fetch(request))
        var byID: [UUID: Thought] = [:]
        byID.reserveCapacity(fetched.count)
        for item in fetched {
            byID[item.id] = item
        }
        return ids.compactMap { byID[$0] }
    }

    /// 统计未软删、未归档的想法总数（轻量 SQL COUNT，不实例化托管对象）
    func countAllActive() throws -> Int {
        let request = Thought.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil AND isArchived == NO")
        return try context.count(for: request)
    }

    /// 是否存在正在 AI 整理中的想法（fetchLimit=1，避免列表 body 全量扫描万级数组）
    func hasProcessingThoughts() -> Bool {
        let request = Thought.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil AND isArchived == NO AND organizedStatus == %@", "processing")
        request.fetchLimit = 1
        return ((try? context.count(for: request)) ?? 0) > 0
    }

    /// 是否存在任意可见 AI 标签（用于首次 AI 教育横幅触发判定，避免遍历全量想法）
    func hasAnyVisibleAITag() -> Bool {
        let request = ThoughtTagAssignment.fetchRequest()
        request.predicate = NSPredicate(
            format: "rejectedAt == nil AND thought.deletedAt == nil AND thought.isArchived == NO "
                + "AND (source == %@ OR (source == %@ AND indexVersion == %d AND indexState == %@))",
            ThoughtTagAssignment.Source.confirmedAI.rawValue,
            ThoughtTagAssignment.Source.ai.rawValue,
            ThoughtTagIndexProjection.currentIndexVersion,
            ThoughtIndexState.active.rawValue
        )
        request.fetchLimit = 20
        guard let rows = try? context.fetch(request) else { return false }
        for row in rows {
            guard let thought = row.thought else { continue }
            if row.sourceEnum == .confirmedAI { return true }
            if row.sourceEnum == .ai,
               row.basisTextHash == ThoughtTagIndexProjection.cachedTextHash(thought.content) {
                return true
            }
        }
        return false
    }

    /// 获取指定时间范围内的想法实体（半开区间 [start, end)，按 createdAt）
    ///
    /// 用于日历聚合：现有 fetchAll 不支持区间，统计类方法只返回计数/分布。
    func fetchThoughts(from start: Date, to end: Date) throws -> [Thought] {
        let request = Thought.fetchRequest()
        request.predicate = NSPredicate(
            format: "createdAt >= %@ AND createdAt < %@ AND deletedAt == nil AND isArchived == NO",
            start as NSDate,
            end as NSDate
        )
        request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: true)]
        // 日历等调用方逐条读话题；不预取会触发每条一次的关系惰性加载。
        // 注意：这里刻意不预取 attachments——附件行内联着原图大二进制（全 App 未开
        // 外部存储），预取会把窗口内所有原图一起拉进内存；缩略图走下面的投影查询。
        request.relationshipKeyPathsForPrefetching = ["topics"]
        return Self.deduplicatingCopies(try context.fetch(request))
    }

    /// 附件缩略图投影（时间窗口与 fetchThoughts 同口径）：SQL 只取缩略图列，
    /// 不触碰 imageData 原图列。直接读托管对象的 thumbnailData 会 fire 附件
    /// 整行，把同行的原图大二进制一并拉进内存——5 图想法一次白读数 MB 且在
    /// 主线程；长廊照片堆、列表缩略图统一改走本通道。
    func fetchAttachmentThumbnails(from start: Date, to end: Date) throws -> [UUID: [Data]] {
        let thoughtID = NSExpressionDescription()
        thoughtID.name = "thoughtID"
        thoughtID.expression = NSExpression(forKeyPath: "thought.id")
        thoughtID.expressionResultType = .UUIDAttributeType

        let request = NSFetchRequest<NSDictionary>(entityName: "ThoughtAttachment")
        request.resultType = .dictionaryResultType
        request.predicate = NSPredicate(
            format: "thought.createdAt >= %@ AND thought.createdAt < %@ "
                + "AND thought.deletedAt == nil AND thought.isArchived == NO "
                + "AND thumbnailData != nil",
            start as NSDate,
            end as NSDate
        )
        request.propertiesToFetch = [thoughtID, "sortOrder", "thumbnailData"]

        let rows = try context.fetch(request)
        // iCloud 同步副本行与正主共享 thought.id、内容一致：投影拿不到物理行号，
        // 无法复刻 deduplicatingCopies 的最小行号口径，按 (id, sortOrder) 去重。
        var byThought: [UUID: [Int16: Data]] = [:]
        for case let row as [String: Any] in rows {
            guard let id = row["thoughtID"] as? UUID,
                  let data = row["thumbnailData"] as? Data else { continue }
            byThought[id, default: [:]][row["sortOrder"] as? Int16 ?? 0] = data
        }
        return byThought.mapValues { $0.sorted { $0.key < $1.key }.map(\.value) }
    }

    /// 根据 ID 获取想法
    /// - Parameter id: UUID
    /// - Returns: Thought 对象，不存在返回 nil
    func fetchById(_ id: UUID) throws -> Thought? {
        let request = Thought.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@ AND deletedAt == nil AND isArchived == NO", id as CVarArg)
        // 同 id 副本时与列表去重同口径（最小物理行号），避免编辑/删除落在列表未展示的副本上
        return Self.deduplicatingCopies(try context.fetch(request)).first
    }

    /// 根据 ID 获取想法（不过滤软删除/归档，用于内部操作）
    func fetchByIdInternal(_ id: UUID) throws -> Thought? {
        let request = Thought.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        return Self.deduplicatingCopies(try context.fetch(request)).first
    }

    /// 根据标签获取想法
    /// - Parameter tagName: 标签名称
    /// - Returns: Thought 数组
    func fetchByTag(_ tagName: String) throws -> [Thought] {
        let request = Thought.fetchRequest()
        let tagPredicate = NSPredicate(format: "ANY tags.name == %@", tagName)
        let deletePredicate = NSPredicate(format: "deletedAt == nil AND isArchived == NO")
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [tagPredicate, deletePredicate])
        request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: false)]
        return Self.deduplicatingCopies(try context.fetch(request))
    }

    /// 根据心情获取想法
    /// - Parameter mood: 心情类型
    /// - Returns: Thought 数组
    func fetchByMood(_ mood: String) throws -> [Thought] {
        let request = Thought.fetchRequest()
        let moodPredicate = NSPredicate(format: "mood == %@", mood)
        let deletePredicate = NSPredicate(format: "deletedAt == nil AND isArchived == NO")
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [moodPredicate, deletePredicate])
        request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: false)]
        return Self.deduplicatingCopies(try context.fetch(request))
    }

    /// 搜索想法
    /// - Parameters:
    ///   - query: 搜索关键词
    ///   - filters: 筛选条件
    /// - Returns: Thought 数组
    func search(query: String, filters: ThoughtFilters? = nil) throws -> [Thought] {
        let request = Thought.fetchRequest()
        var predicates: [NSPredicate] = [NSPredicate(format: "deletedAt == nil AND isArchived == NO")]

        // 搜索内容或标签
        if !query.isEmpty {
            let contentPredicate = NSPredicate(format: "content CONTAINS[cd] %@", query)
            let tagPredicate = NSPredicate(format: "ANY tags.name CONTAINS[cd] %@", query)
            predicates.append(NSCompoundPredicate(orPredicateWithSubpredicates: [contentPredicate, tagPredicate]))
        }

        // 心情筛选
        if let mood = filters?.mood {
            predicates.append(NSPredicate(format: "mood == %@", mood))
        }

        // 日期范围筛选
        if let startDate = filters?.startDate {
            predicates.append(NSPredicate(format: "createdAt >= %@", startDate as CVarArg))
        }
        if let endDate = filters?.endDate {
            predicates.append(NSPredicate(format: "createdAt <= %@", endDate as CVarArg))
        }

        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: false)]

        return Self.deduplicatingCopies(try context.fetch(request))
    }

    // MARK: - Create Operations

    /// 创建新想法（支持双写：同时写 Thought.tags 和 ThoughtTagAssignment）
    /// - Parameters:
    ///   - content: 内容
    ///   - mood: 心情
    ///   - manualTags: 手动选择的标签
    ///   - inlineTags: 正文内 #标签 自动提取的标签
    ///   - imageData: 图片数据
    ///   - richContentJSON: 结构化内容（含 #/@ Token 时非空）
    /// - Returns: 创建的 Thought 对象
    @discardableResult
    func create(
        content: String,
        mood: String? = nil,
        manualTags: [String] = [],
        inlineTags: [String] = [],
        imageData: Data? = nil,
        richContentJSON: String? = nil
    ) throws -> Thought {
        let thought = Thought(context: context)
        thought.id = UUID()
        thought.content = content
        thought.createdAt = Date()
        thought.updatedAt = Date()
        thought.mood = mood
        thought.orderIndex = 0
        thought.imageData = imageData
        thought.isSoftDeleted = false
        thought.createdDeviceId = HoloBackendDeviceIdentity.shared.deviceId
        thought.richContentJSON = richContentJSON
        thought.firstLine = RichContentSerializer.firstLine(fromPlainText: content)

        // 初始化 organizedStatus：关闭自动分类时仍允许用户稍后手动整理。
        thought.organizedStatus = ThoughtAIClassificationPolicy.initialStatus(
            contentLength: content.count,
            isEnabled: ThoughtAIClassificationPolicy.isEnabled()
        )

        // 双写：同时写 Thought.tags（旧 UI 兼容）和 ThoughtTagAssignment（新数据源）
        for tagName in manualTags.map({ ThoughtTagNormalizer.displayName($0) }) where !tagName.isEmpty {
            let tag = try getOrCreateTag(name: tagName)
            tag.lastUsedAt = Date()
            thought.addTags(tag)
            createAssignmentInternal(thought: thought, tag: tag, source: .manual, confidence: 1.0)
        }

        let normalizedManualTagKeys = Set(manualTags.map { ThoughtTagNormalizer.key($0) })
        for tagName in inlineTags.map({ ThoughtTagNormalizer.displayName($0) }) where !tagName.isEmpty {
            // 去重：如果 manualTags 已包含该标签，不再重复创建 assignment
            guard !normalizedManualTagKeys.contains(ThoughtTagNormalizer.key(tagName)) else { continue }
            let tag = try getOrCreateTag(name: tagName)
            tag.lastUsedAt = Date()
            thought.addTags(tag)
            createAssignmentInternal(thought: thought, tag: tag, source: .inline, confidence: 1.0)
        }

        try context.save()
        return thought
    }

    /// 兼容旧调用方：合并标签后创建
    @discardableResult
    func create(
        content: String,
        mood: String? = nil,
        tags: [String] = [],
        imageData: Data? = nil
    ) throws -> Thought {
        try create(
            content: content,
            mood: mood,
            manualTags: tags,
            inlineTags: [],
            imageData: imageData
        )
    }

    // MARK: - Update Operations

    /// 更新想法（支持双写）
    /// - Parameters:
    ///   - id: 想法 ID
    ///   - content: 新内容
    ///   - mood: 新心情
    ///   - tags: 标签数组（兼容旧调用：视为 inline 来源，与正文 #标签 同等）
    ///   - inlineTags: 正文 #标签 自动提取（与 tags 等价合并，来源标 inline）
    ///   - richContentJSON: 双层可选：外层 nil=不改动；外层非 nil 时写入（内层 nil=清除结构化内容）
    /// - Returns: 更新后的 Thought 对象
    ///
    /// 标签重建策略（修复「编辑后标签幽灵 / AI 标签丢失」）：
    ///   - 清理旧的 manual + inline assignment（这些是用户可编辑的）
    ///   - 保留 ai / confirmedAI / rejectedAI assignment（AI 识别结果不应被编辑动作清空）
    ///   - Thought.tags 关系整体重建为「manual + inline + ai + confirmedAI」的并集
    @discardableResult
    func update(
        _ id: UUID,
        content: String? = nil,
        mood: String? = nil,
        tags: [String]? = nil,
        inlineTags: [String]? = nil,
        richContentJSON: String?? = nil
    ) throws -> Thought {
        guard let thought = try fetchById(id) else {
            throw ThoughtError.notFound
        }

        let previousContent = thought.content
        if let content = content {
            thought.content = content
            thought.firstLine = RichContentSerializer.firstLine(fromPlainText: content)
        }
        if let mood = mood {
            thought.mood = mood
        }
        if let richContentJSON = richContentJSON {
            thought.richContentJSON = richContentJSON
        }

        // V2 §5.5：正文实变且新内容与已整理版本不同 → 回 pending 等待重排。
        // 否则编辑过的想法停留在 organized/skipped，旧 AI 标签因 basisTextHash 失效而消失，
        // 却永远不会被任何入口（启动 rebuild 只取 pending、批量排除 organized）重新拾取。
        if let content, content != previousContent {
            let newHash = ThoughtTagIndexProjection.textHash(content)
            let reorganizableStatuses: Set<String> = ["unprocessed", "organized", "failed", "skipped"]
            if newHash != thought.indexCompletedHash,
               reorganizableStatuses.contains(thought.organizedStatus) {
                thought.organizedStatus = "pending"
                thought.indexRequestedHash = nil
            }
        }

        thought.updatedAt = Date()

        // 合并 tags 与 inlineTags（编辑器实际只传其一；保留两个参数为向后兼容）
        let effectiveInlineTags: [String]? = {
            if tags == nil && inlineTags == nil { return nil }
            var combined: [String] = []
            if let tags { combined.append(contentsOf: tags) }
            if let inlineTags { combined.append(contentsOf: inlineTags) }
            return combined
        }()

        // 更新标签（双写）—— 仅当调用方显式传入 tags 或 inlineTags
        if let effectiveInlineTags {
            // 归一化 + 去重（保持顺序）
            var seen = Set<String>()
            let normalizedTags = effectiveInlineTags
                .map { ThoughtTagNormalizer.displayName($0) }
                .filter { !$0.isEmpty }
                .filter { seen.insert(ThoughtTagNormalizer.key($0)).inserted }

            // 1. 清理旧的 manual + inline assignment（用户可编辑身份）
            //    保留 ai / confirmedAI / rejectedAI（AI 识别结果与本次编辑正交）
            let userEditableSources: Set<String> = [
                ThoughtTagAssignment.Source.manual.rawValue,
                ThoughtTagAssignment.Source.inline.rawValue
            ]
            if let existingAssignments = thought.tagAssignments as? Set<ThoughtTagAssignment> {
                for assignment in existingAssignments where userEditableSources.contains(assignment.source) {
                    context.delete(assignment)
                }
            }

            // 2. 清除旧 Thought.tags 关联（下面整体重建）
            thought.tags?.forEach { tag in
                if let tag = tag as? ThoughtTag {
                    thought.removeTags(tag)
                }
            }

            // 3. 写入新标签（inline source）
            for tagName in normalizedTags {
                let tag = try getOrCreateTag(name: tagName)
                tag.lastUsedAt = Date()
                thought.addTags(tag)
                createAssignmentInternal(thought: thought, tag: tag, source: .inline, confidence: 1.0)
            }

            // 4. 重建 Thought.tags：把保留的 AI 标签关系也加回（旧 UI 读 tagArray）
            let newInlineTagKeys = Set(normalizedTags.map { ThoughtTagNormalizer.key($0) })
            if let existingAssignments = thought.tagAssignments as? Set<ThoughtTagAssignment> {
                for assignment in existingAssignments {
                    guard let tag = assignment.tag else { continue }
                    let key = ThoughtTagNormalizer.key(tag.name)
                    // 跳过刚写入的（已 addTags）和已被用户拒绝的（rejectedAI 不展示）
                    if newInlineTagKeys.contains(key) { continue }
                    if assignment.source == ThoughtTagAssignment.Source.rejectedAI.rawValue { continue }
                    thought.addTags(tag)
                }
            }
        }

        try context.save()
        return thought
    }

    // MARK: - AI 改写（覆盖前留旧值）

    /// AI 改写想法的专用入口：覆盖前先把「修改前的这条想法」另存一条进回收站，再改写原想法。
    ///
    /// 另存的那条带独立回收站批次（摘要「AI 修改前的想法 · 首行」），可在「设置 → 回收站」查看，
    /// 或恢复成一条独立的想法；原想法保留原 id 与全部链接关系（任务来源、引用、附件、话题都不受影响）。
    /// 另存与改写落在同一次 save：要么旧值已留存且已改写，要么两者都没发生。
    /// 调用方须保证 content / mood / tags 至少一项非 nil（没有要改的内容就不该走到这里）。
    ///
    /// 改写正文时一并清掉结构化内容（richContentJSON）：编辑器优先按它渲染，不清会出现
    /// 「列表是新正文、编辑器打开还是旧内容」的两套事实。
    /// - Parameters:
    ///   - id: 想法 ID
    ///   - content: 新正文；nil 表示不改正文
    ///   - mood: 新心情；nil 表示不改心情
    ///   - tags: 新标签；nil 表示不改标签
    /// - Returns: 改写后的想法，以及另存进回收站的「修改前原文」
    @discardableResult
    func updateKeepingPreviousVersionInRecycleBin(
        _ id: UUID,
        content: String? = nil,
        mood: String? = nil,
        tags: [String]? = nil
    ) throws -> (updated: Thought, previousVersion: Thought) {
        guard let thought = try fetchById(id) else {
            throw ThoughtError.notFound
        }

        let previousVersion = archiveAsPreviousVersion(thought)
        // 改了正文 → 清掉结构化内容，纯文本成为唯一事实源；没改正文 → 不动
        let richContentJSON: String?? = content == nil ? nil : .some(nil)
        let updated = try update(
            id,
            content: content,
            mood: mood,
            tags: tags,
            richContentJSON: richContentJSON
        )
        return (updated, previousVersion)
    }

    /// 把想法的现状复制成一条独立记录并直接软删进回收站（不 save，由调用方与后续改写同一次提交）。
    ///
    /// 保留原创建时间：恢复后它回到当初写下的那天，而不是混进今天。
    /// 只带用户自己关联的标签（手动 / 行内 / 已确认的 AI 标签），与 AI 可见性判定同口径；
    /// 直接复用原标签对象而不走 getOrCreateTag，避免刷新标签的使用次数与最近使用时间。
    private func archiveAsPreviousVersion(_ source: Thought) -> Thought {
        let now = Date()
        let sourceFirstLine = source.firstLine ?? RichContentSerializer.firstLine(fromPlainText: source.content)
        let batch = RecycleBinService.makeSingleItemBatch(
            module: .thought,
            summary: String(localized: "AI 修改前的想法 · \(shortTitle(for: sourceFirstLine))"),
            context: context,
            now: now
        )

        let copy = Thought(context: context)
        copy.id = UUID()
        copy.content = source.content
        copy.firstLine = sourceFirstLine
        copy.createdAt = source.createdAt
        copy.updatedAt = now
        copy.mood = source.mood
        copy.orderIndex = source.orderIndex
        copy.imageData = source.imageData
        copy.isSoftDeleted = true
        copy.createdDeviceId = source.createdDeviceId
        copy.richContentJSON = source.richContentJSON
        copy.appearanceRaw = source.appearanceRaw
        copy.organizedStatus = ThoughtAIClassificationPolicy.initialStatus(
            contentLength: source.content.count,
            isEnabled: ThoughtAIClassificationPolicy.isEnabled()
        )
        copy.markDeleted(batchId: batch.id, at: now)

        if let assignments = source.tagAssignments as? Set<ThoughtTagAssignment> {
            for assignment in assignments {
                guard assignment.rejectedAt == nil,
                      ThoughtAIAudience.userAssociationSources.contains(assignment.source),
                      let sourceKind = ThoughtTagAssignment.Source(rawValue: assignment.source),
                      let tag = assignment.tag else { continue }
                copy.addTags(tag)
                createAssignmentInternal(thought: copy, tag: tag, source: sourceKind, confidence: assignment.confidence)
            }
        }
        return copy
    }

    // MARK: - Delete Operations

    /// 删除想法（软删除）
    /// 单条删除同样建批次进回收站（东林 2026-09-06 拍板：保留 30 天、可自助恢复），
    /// 与模块清空共用同一套展示/恢复/过期清理链路。
    /// - Parameter id: 想法 ID
    func delete(_ id: UUID) throws {
        guard let thought = try fetchByIdInternal(id), thought.deletedAt == nil, !thought.isSoftDeleted else {
            throw ThoughtError.notFound
        }

        // 软删除：标记 isSoftDeleted（遗留字段）+ 统一 deletedAt，不断开引用关系
        let batch = RecycleBinService.makeSingleItemBatch(
            module: .thought,
            summary: String(localized: "删除想法 · \(shortTitle(for: thought.firstLine))"),
            context: context
        )
        thought.isSoftDeleted = true
        thought.markDeleted(batchId: batch.id)
        thought.updatedAt = Date()

        try context.save()
    }

    /// 回收站批次摘要用的短标题（超长截断，空内容给占位）
    private func shortTitle(for firstLine: String?) -> String {
        let source = firstLine?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !source.isEmpty else { return String(localized: "图片想法") }
        return source.count > 16 ? String(source.prefix(16)) + "…" : source
    }

    /// 硬删除想法（用于彻底删除）
    /// - Parameter id: 想法 ID
    func hardDelete(_ id: UUID) throws {
        guard let thought = try fetchById(id) else {
            throw ThoughtError.notFound
        }

        // 清理附件文件（Core Data 级联删除前先清理磁盘）
        deleteAllAttachmentFiles(for: thought)

        // 删除相关的引用关系
        if let references = thought.references as? Set<ThoughtReference> {
            references.forEach { context.delete($0) }
        }
        if let referencedBy = thought.referencedBy as? Set<ThoughtReference> {
            referencedBy.forEach { context.delete($0) }
        }

        // ThoughtTagAssignment 通过 cascade delete rule 自动级联删除
        // ThoughtAttachment 通过 cascade delete rule 自动级联删除
        // Topic 多对多关系通过 nullify 自动断开

        context.delete(thought)
        try context.save()
    }

    // MARK: - Archive Operations

    /// 归档想法
    /// - Parameter id: UUID
    func archive(_ id: UUID) throws {
        let request = Thought.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@ AND deletedAt == nil", id as CVarArg)

        guard let thought = try context.fetch(request).min(by: { Self.physicalRowNumber($0) < Self.physicalRowNumber($1) }) else {
            throw ThoughtError.notFound
        }

        thought.isArchived = true
        thought.updatedAt = Date()

        try context.save()
    }

    /// 取消归档想法
    /// - Parameter id: UUID
    func unarchive(_ id: UUID) throws {
        let request = Thought.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@ AND deletedAt == nil", id as CVarArg)

        guard let thought = try context.fetch(request).min(by: { Self.physicalRowNumber($0) < Self.physicalRowNumber($1) }) else {
            throw ThoughtError.notFound
        }

        thought.isArchived = false
        thought.updatedAt = Date()

        try context.save()
    }

    /// 获取已归档的想法
    /// - Returns: Thought 数组
    func fetchArchived() throws -> [Thought] {
        let request = Thought.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil AND isArchived == YES")
        request.sortDescriptors = [NSSortDescriptor(key: "updatedAt", ascending: false)]
        return Self.deduplicatingCopies(try context.fetch(request))
    }

    // MARK: - Reference Operations

    /// 添加引用关系
    /// - Parameters:
    ///   - sourceId: 引用发起方 ID
    ///   - targetId: 被引用方 ID
    func addReference(sourceId: UUID, targetId: UUID) throws {
        guard let source = try fetchById(sourceId),
              let target = try fetchById(targetId) else {
            throw ThoughtError.notFound
        }

        let reference = ThoughtReference(context: context)
        reference.id = UUID()
        reference.createdAt = Date()
        reference.sourceThought = source
        reference.targetThought = target

        try context.save()
    }

    /// 移除引用关系
    /// - Parameters:
    ///   - sourceId: 引用发起方 ID
    ///   - targetId: 被引用方 ID
    func removeReference(sourceId: UUID, targetId: UUID) throws {
        let request = ThoughtReference.fetchRequest()
        let sourcePredicate = NSPredicate(format: "sourceThought.id == %@", sourceId as CVarArg)
        let targetPredicate = NSPredicate(format: "targetThought.id == %@", targetId as CVarArg)
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [sourcePredicate, targetPredicate])

        guard let reference = try context.fetch(request).first else {
            return
        }

        context.delete(reference)
        try context.save()
    }

    /// 获取想法引用的其他想法
    /// - Parameter id: 想法 ID
    /// - Returns: Thought 数组
    func getReferences(for id: UUID) throws -> [Thought] {
        guard let thought = try fetchById(id) else {
            throw ThoughtError.notFound
        }

        return (thought.references as? Set<ThoughtReference>)?
            .compactMap { $0.targetThought }
            .filter { $0.deletedAt == nil } ?? []
    }

    /// 获取引用该想法的其他想法
    /// - Parameter id: 想法 ID
    /// - Returns: Thought 数组
    func getReferencedBy(id: UUID) throws -> [Thought] {
        guard let thought = try fetchById(id) else {
            throw ThoughtError.notFound
        }

        return (thought.referencedBy as? Set<ThoughtReference>)?
            .compactMap { $0.sourceThought }
            .filter { $0.deletedAt == nil } ?? []
    }

    // MARK: - Tag Operations

    /// 获取所有标签
    /// - Returns: ThoughtTag 数组
    func getAllTags() throws -> [ThoughtTag] {
        let request = ThoughtTag.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil")
        request.sortDescriptors = [
            NSSortDescriptor(key: "usageCount", ascending: false),
            NSSortDescriptor(key: "name", ascending: true),
            NSSortDescriptor(key: "id", ascending: true)
        ]
        return try context.fetch(request)
    }

    /// 侧栏「我的 #标签」范围查询（2026-09-24 方案 §6.5）：
    /// 全路径口径——标签路径 == pathKey，或以「pathKey/」开头（选父含全部子路径）；
    /// 不得沿用 fetchThoughtsByAITag 的叶段合并口径（`工作/想法` ≠ `生活/想法`），
    /// 也不混入未接受的纯 AI 标签。标签实体量级小，先匹配标签再走反向关系。
    func fetchThoughtsByUserTag(pathKey: String) throws -> [Thought] {
        let request = ThoughtTag.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil")
        let tags = try context.fetch(request)
        let matched = tags.filter { tag in
            let key = ThoughtTagNormalizer.key(ThoughtTagNormalizer.displayPath(tag.name))
            return ThoughtTagNormalizer.matchesFullPath(tagKey: key, scopePathKey: pathKey)
        }
        var seen = Set<UUID>()
        var result: [Thought] = []
        for tag in matched {
            guard let tagThoughts = tag.thoughts as? Set<Thought> else { continue }
            for thought in tagThoughts.sorted(by: { $0.createdAt > $1.createdAt }) {
                guard thought.deletedAt == nil, thought.isArchived == false,
                      seen.insert(thought.id).inserted else { continue }
                result.append(thought)
            }
        }
        result.sort { $0.createdAt > $1.createdAt }
        return result
    }

    /// 获取「用户认可的标签」名称（用于 AI 打标签时优先复用）
    /// 定义：存在至少一条 source ∈ {manual, inline, confirmedAI} 的 ThoughtTagAssignment、
    /// 且所属想法未删除的 ThoughtTag。
    /// 与 getRecentTagNames 的区别：后者按 usageCount 取前 N 不分来源，用户手动标签（用量低）
    /// 会被高频 AI 碎标签挤出；本方法保证用户手动建/确认过的标签全量进入 AI 视野。
    /// - Parameter limit: 数量上限（控 token，用户认可标签典型 <30 不会触顶）
    /// - Returns: 标签名称数组（按 usageCount 降序、名称升序）
    func fetchUserRecognizedTagNames(limit: Int = 60) -> [String] {
        let request = ThoughtTag.fetchRequest()
        let recognizedSources = [
            ThoughtTagAssignment.Source.manual.rawValue,
            ThoughtTagAssignment.Source.inline.rawValue,
            ThoughtTagAssignment.Source.confirmedAI.rawValue
        ]
        request.predicate = NSPredicate(
            format: "SUBQUERY(assignments, $a, $a.source IN %@ AND $a.thought.deletedAt == nil).@count > 0",
            recognizedSources
        )
        request.sortDescriptors = [
            NSSortDescriptor(key: "usageCount", ascending: false),
            NSSortDescriptor(key: "name", ascending: true)
        ]
        request.fetchLimit = limit
        return (try? context.fetch(request).map { $0.name }) ?? []
    }

    /// 获取「未被用户认可的 AI 标签」名称（推荐池 AI 分组展示用）
    /// 定义：存在至少一条 source == ai 的 ThoughtTagAssignment、
    /// 且不存在任何 source ∈ {manual, inline, confirmedAI} 的 assignment 的 ThoughtTag。
    /// 与 fetchUserRecognizedTagNames 互斥——用户认可过的标签归「我的标签」组，
    /// 纯 AI 标签归本组；rejectedAI-only（仅被用户拒绝、无有效 ai 标注）不进入任何组。
    /// - Parameter limit: 数量上限（控 UI 展示长度）
    /// - Returns: 标签名称数组（按 usageCount 降序、名称升序）
    func fetchUnrecognizedAITagNames(limit: Int = 40) -> [String] {
        let request = ThoughtTag.fetchRequest()
        let aiSource = ThoughtTagAssignment.Source.ai.rawValue
        let recognizedSources = [
            ThoughtTagAssignment.Source.manual.rawValue,
            ThoughtTagAssignment.Source.inline.rawValue,
            ThoughtTagAssignment.Source.confirmedAI.rawValue
        ]
        let hasAI = NSPredicate(
            format: "SUBQUERY(assignments, $a, $a.source == %@ AND $a.thought.deletedAt == nil).@count > 0",
            aiSource
        )
        let notRecognized = NSPredicate(
            format: "SUBQUERY(assignments, $a, $a.source IN %@ AND $a.thought.deletedAt == nil).@count == 0",
            recognizedSources
        )
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [hasAI, notRecognized])
        request.sortDescriptors = [
            NSSortDescriptor(key: "usageCount", ascending: false),
            NSSortDescriptor(key: "name", ascending: true)
        ]
        request.fetchLimit = limit
        return (try? context.fetch(request).map { $0.name }) ?? []
    }

    /// P1 标签治理：统计标签的活跃 assignment 数（删除/合并前展示受影响想法数）
    /// - Parameter tagName: 标签名（路径或叶子词，按归一化 key 匹配）
    /// - Returns: 未软删想法上的有效 assignment 数量
    func countActiveAssignments(tagName: String) -> Int {
        let key = ThoughtTagNormalizer.key(tagName)
        guard !key.isEmpty else { return 0 }
        let request = ThoughtTagAssignment.fetchRequest()
        request.predicate = NSPredicate(
            format: "thought.deletedAt == nil AND tag.name != nil"
        )
        let all = (try? context.fetch(request)) ?? []
        return all.filter { ThoughtTagNormalizer.key($0.tag?.name ?? "") == key }.count
    }

    /// P1 标签治理：「确认采用」= 把该标签下所有 source == ai 的 assignment 批量转为 confirmedAI
    /// - Parameter tagName: 标签名（按归一化 key 匹配）
    /// - Returns: 转换的 assignment 数量；出错抛出
    @discardableResult
    func confirmAITagAssignments(tagName: String) throws -> Int {
        let key = ThoughtTagNormalizer.key(tagName)
        guard !key.isEmpty else { return 0 }
        let request = ThoughtTagAssignment.fetchRequest()
        request.predicate = NSPredicate(
            format: "source == %@ AND thought.deletedAt == nil",
            ThoughtTagAssignment.Source.ai.rawValue
        )
        let pending = (try? context.fetch(request)) ?? []
        var converted = 0
        for assignment in pending where ThoughtTagNormalizer.key(assignment.tag?.name ?? "") == key {
            assignment.source = ThoughtTagAssignment.Source.confirmedAI.rawValue
            converted += 1
        }
        if converted > 0 { try context.save() }
        return converted
    }

    /// 获取或创建标签（internal 供 RichContent 扩展复用，外部调用方需自行 save）
    /// - Parameter name: 标签名称
    /// - Returns: ThoughtTag 对象
    func getOrCreateTag(name: String) throws -> ThoughtTag {
        let displayName = ThoughtTagNormalizer.displayName(name)
        let key = ThoughtTagNormalizer.key(displayName)
        let request = ThoughtTag.fetchRequest()
        // 不复用回收站里的已删标签行：清空想法批次后同名标签要新建活行，
        // 否则活想法挂死标签（侧栏按 deletedAt 过滤看不见）且恢复批次时新旧数据互搅（2026-10-31 审计 A8）
        request.predicate = NSPredicate(format: "deletedAt == nil")
        let tags = try context.fetch(request)

        if let tag = tags.first(where: { ThoughtTagNormalizer.key($0.name) == key }) {
            if tag.name != displayName, !displayName.isEmpty {
                tag.name = displayName
            }
            // 增加使用次数
            tag.usageCount += 1
            return tag
        } else {
            guard let tag = NSEntityDescription.insertNewObject(
                forEntityName: "ThoughtTag",
                into: context
            ) as? ThoughtTag else {
                throw NSError(
                    domain: "ThoughtRepository",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "无法创建 ThoughtTag 实体"]
                )
            }
            tag.id = UUID()
            tag.name = displayName
            tag.usageCount = 1
            return tag
        }
    }

    /// 清除所有观点数据（Thought + ThoughtTag + ThoughtReference + ThoughtTagAssignment + Topic + ThoughtAttachment）
    func deleteAllThoughtData() throws {
        // 先清理所有想法的附件文件
        let thoughtRequest = Thought.fetchRequest()
        if let allThoughts = try? context.fetch(thoughtRequest) {
            for thought in allThoughts {
                deleteAllAttachmentFiles(for: thought)
            }
        }

        let entities = ["ThoughtAttachment", "ThoughtReference", "ThoughtTagAssignment", "Topic", "Thought", "ThoughtTag"]
        for entity in entities {
            let request = NSFetchRequest<NSManagedObject>(entityName: entity)
            let objects = try context.fetch(request)
            for obj in objects {
                context.delete(obj)
            }
        }
        try context.save()
    }

    /// 删除未使用的标签
    /// - Parameter name: 标签名称
    func deleteTag(_ name: String) throws {
        let request = ThoughtTag.fetchRequest()
        request.predicate = NSPredicate(format: "name == %@", name)

        guard let tag = try context.fetch(request).first else {
            return
        }

        // 检查是否有思想使用该标签
        if let thoughts = tag.thoughts as? Set<Thought>, !thoughts.isEmpty {
            throw ThoughtError.tagInUse
        }

        context.delete(tag)
        try context.save()
    }

    // MARK: - ThoughtTagAssignment Operations

    /// 为想法创建标签分配
    /// - Parameters:
    ///   - thoughtId: 想法 ID
    ///   - tagName: 标签名称
    ///   - source: 标签来源
    ///   - confidence: 置信度
    func createTagAssignment(
        thoughtId: UUID,
        tagName: String,
        source: ThoughtTagAssignment.Source,
        confidence: Double
    ) throws {
        guard let thought = try fetchByIdInternal(thoughtId) else {
            throw ThoughtError.notFound
        }
        let tag = try getOrCreateTag(name: tagName)
        createAssignmentInternal(thought: thought, tag: tag, source: source, confidence: confidence)
        try context.save()
    }

    /// 用本次安全校验后的结果替换旧的“未确认 AI 标签”。
    /// 手动、行内和 confirmedAI 标签均保留，避免重跑破坏用户已经认可的内容。
    func replaceUnconfirmedAITagAssignments(
        thoughtId: UUID,
        tagNames: [String],
        confidence: Double
    ) throws {
        guard let thought = try fetchByIdInternal(thoughtId) else {
            throw ThoughtError.notFound
        }

        for assignment in (thought.tagAssignments as? Set<ThoughtTagAssignment>) ?? []
        where assignment.source == ThoughtTagAssignment.Source.ai.rawValue {
            context.delete(assignment)
        }

        for tagName in tagNames {
            let tag = try getOrCreateTag(name: tagName)
            createAssignmentInternal(
                thought: thought,
                tag: tag,
                source: .ai,
                confidence: confidence
            )
        }
        try context.save()
    }

    /// 获取想法的标签分配
    /// - Parameters:
    ///   - thoughtId: 想法 ID
    ///   - sourceFilter: 可选的来源过滤
    /// - Returns: ThoughtTagAssignment 数组
    func fetchAssignments(
        thoughtId: UUID,
        sourceFilter: [ThoughtTagAssignment.Source]? = nil
    ) throws -> [ThoughtTagAssignment] {
        guard let thought = try fetchByIdInternal(thoughtId) else {
            throw ThoughtError.notFound
        }

        guard let assignments = thought.tagAssignments as? Set<ThoughtTagAssignment> else {
            return []
        }

        var result = Array(assignments)

        if let sourceFilter = sourceFilter {
            let sourceValues = sourceFilter.map { $0.rawValue }
            result = result.filter { sourceValues.contains($0.source) }
        }

        return result.sorted { $0.assignedAt > $1.assignedAt }
    }

    /// 获取想法的可展示 AI 标签分配（source == ai 或 confirmedAI，排除 rejectedAI）
    /// - Parameter thoughtId: 想法 ID
    /// - Returns: ThoughtTagAssignment 数组
    func fetchVisibleAIAssignments(thoughtId: UUID) throws -> [ThoughtTagAssignment] {
        try fetchAssignments(
            thoughtId: thoughtId,
            sourceFilter: [.ai, .confirmedAI]
        )
    }

    // MARK: - AI 标签池聚合（知识树抽屉）

    /// AI 标签池聚合桶（按 tagName 分组）
    struct AITagBucket: Identifiable {
        /// 用 tagName 作唯一标识
        var id: String { tagName }
        /// 标签名
        let tagName: String
        /// 命中该标签的 .ai/.confirmedAI assignment 数
        let assignmentCount: Int
        /// 按来源拆分，key 为 Source.rawValue（"ai" / "confirmedAI"）
        let sourceBreakdown: [String: Int]
    }

    /// 聚合标签池：按可见来源且 rejectedAt == nil 的 assignment 聚合。
    /// 手动 / 正文 / AI 同名标签必须合并成同一标签桶，避免知识树拆成两套体系。
    /// - Parameter excludeAbsorbed: true 时排除已被 Topic 收纳的 assignment（Thought+Tag+Topic 三者交集，P1.5.4 接入）
    /// - Returns: 按 tagName 分组的桶（assignmentCount 降序，同 count 按 name 升序）
    /// - Note: 走 ThoughtTagAssignment，不走 Thought.tags（spec §10-3 数据源割裂）
    func fetchAITagBuckets(excludeAbsorbed: Bool = false) throws -> [AITagBucket] {
        let request = ThoughtTagAssignment.fetchRequest()
        let visibleSources = Self.visibleTagSourceValues
        let sourcePredicate = NSPredicate(format: "source IN %@", visibleSources)
        let notRejectedPredicate = NSPredicate(format: "rejectedAt == nil")
        let thoughtAlivePredicate = NSPredicate(format: "thought.deletedAt == nil")
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [sourcePredicate, notRejectedPredicate, thoughtAlivePredicate])

        let assignments = try context.fetch(request)

        // P1.5.4: excludeAbsorbed == true 时排除已被 Topic 收纳的 assignment（Thought+Tag+Topic 三者交集）
        let effectiveAssignments: [ThoughtTagAssignment]
        if excludeAbsorbed {
            let service = TopicService()
            effectiveAssignments = assignments.filter { !service.isAbsorbed($0) }
        } else {
            effectiveAssignments = assignments
        }

        // 按归一化 tag.name 分组；assignmentCount 表示命中的去重观点数，不让同一观点同名多来源重复膨胀。
        var groups: [String: (displayName: String, thoughtIds: Set<UUID>, breakdown: [String: Int])] = [:]
        for assignment in effectiveAssignments {
            guard let tag = assignment.tag, let thoughtId = assignment.thought?.id else { continue }
            let tagName = ThoughtTagNormalizer.displayName(tag.name)
            guard !tagName.isEmpty else { continue }
            let key = ThoughtTagNormalizer.key(tagName)
            var group = groups[key] ?? (displayName: tagName, thoughtIds: [], breakdown: [:])
            group.thoughtIds.insert(thoughtId)
            group.breakdown[assignment.source, default: 0] += 1
            groups[key] = group
        }

        return groups.map { _, value in
            AITagBucket(tagName: value.displayName, assignmentCount: value.thoughtIds.count, sourceBreakdown: value.breakdown)
        }
        .sorted { lhs, rhs in
            lhs.assignmentCount != rhs.assignmentCount
                ? lhs.assignmentCount > rhs.assignmentCount
                : lhs.tagName < rhs.tagName
        }
    }

    /// 按标签筛选观点：命中该 tag 的可见 assignment 的观点。
    /// 性能优化：先在体量很小的 ThoughtTag 表中按双形态身份匹配标签，
    /// 再按匹配标签查有效 ThoughtTagAssignment，避免在万级 Thought 上做全表 SUBQUERY + 逐条 fault。
    /// - Parameter tagName: AI 标签名
    func fetchThoughtsByAITag(_ tagName: String) throws -> [Thought] {
        let tagRequest = ThoughtTag.fetchRequest()
        tagRequest.predicate = NSPredicate(format: "deletedAt == nil")
        let allTags = try context.fetch(tagRequest)
        let matchedTags = allTags.filter { ThoughtTagNormalizer.sharesIdentity($0.name, tagName) }
        guard !matchedTags.isEmpty else { return [] }

        let assignRequest = ThoughtTagAssignment.fetchRequest()
        assignRequest.predicate = NSPredicate(
            format: "tag IN %@ AND source IN %@ AND rejectedAt == nil AND thought.deletedAt == nil AND thought.isArchived == NO",
            matchedTags,
            Self.visibleTagSourceValues
        )
        assignRequest.relationshipKeyPathsForPrefetching = ["thought"]
        let assignments = try context.fetch(assignRequest)
        var seen = Set<UUID>()
        var matches: [Thought] = []
        for assignment in assignments {
            guard let thought = assignment.thought,
                  thought.deletedAt == nil,
                  thought.isArchived == false else { continue }
            if seen.insert(thought.id).inserted {
                matches.append(thought)
            }
        }
        matches.sort { $0.createdAt > $1.createdAt }
        return Self.deduplicatingCopies(matches)
    }

    /// 未归类观点：没有进入任何“用户启用的分类主题”。
    /// 历史 active/candidate Topic 不再污染新主题维度的未归类口径。
    func fetchUnclassifiedThoughts() throws -> [Thought] {
        let request = Thought.fetchRequest()
        let deletePredicate = NSPredicate(format: "deletedAt == nil AND isArchived == NO")
        let classificationPredicate = NSPredicate(
            format: "SUBQUERY(topics, $topic, $topic.status == %@).@count == 0",
            Topic.TopicStatus.classification.rawValue
        )
        request.predicate = NSCompoundPredicate(
            andPredicateWithSubpredicates: [deletePredicate, classificationPredicate]
        )
        request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: false)]
        return Self.deduplicatingCopies(try context.fetch(request))
    }

    // MARK: - 待确认池（知识树 v1：低置信主题归属集中确认）

    /// 待确认阈值：AI 置信度低于该值的主题归属进待确认池
    static let topicConfirmationThreshold: Double = ThoughtOrganizationPresentationPolicy.topicConfirmationThreshold

    /// 待确认观点：AI 已挂分类主题但把握不足（0 < topicConfidence < 阈值）且已完成整理。
    /// 手动移入/用户确认过的想法置信度为 1，不会出现在这里；
    /// 存量数据（字段默认 0）同样被 >0 条件排除，只影响新整理的想法。
    func fetchThoughtsPendingTopicConfirmation() throws -> [Thought] {
        let request = Thought.fetchRequest()
        let deletePredicate = NSPredicate(format: "deletedAt == nil AND isArchived == NO")
        let organizedPredicate = NSPredicate(format: "organizedStatus == %@", "organized")
        let classificationPredicate = NSPredicate(
            format: "SUBQUERY(topics, $topic, $topic.status == %@).@count > 0",
            Topic.TopicStatus.classification.rawValue
        )
        let confidencePredicate = NSPredicate(
            format: "topicConfidence > 0 AND topicConfidence < %f",
            Self.topicConfirmationThreshold
        )
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            deletePredicate, organizedPredicate, classificationPredicate, confidencePredicate
        ])
        request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: false)]
        return Self.deduplicatingCopies(try context.fetch(request))
    }

    /// 用户确认当前主题归属正确（待确认池「放这里」）
    func confirmTopicAssignment(thoughtId: UUID) throws {
        guard let thought = try fetchByIdInternal(thoughtId) else { throw ThoughtError.notFound }
        thought.topicConfidence = 1.0
        try context.save()
    }

    // MARK: - recentAITags（thought_organization v4 复用约束的原料）

    /// 近 90 天 AI 标签叶段名（按命中想法数降序，去重）。
    /// 后端 v4 prompt 将「复用 existingTags/recentAITags」定为硬约束；
    /// 客户端不传该字段时，AI 只能对用户认可标签复用，历史 AI 标签池不参与，标签易发散。
    func fetchRecentAITagLeafNames(maxCount: Int = 30) throws -> [String] {
        let cutoff = Date().addingTimeInterval(-90 * 24 * 3600)
        let request = ThoughtTagAssignment.fetchRequest()
        let sourcePredicate = NSPredicate(format: "source IN %@", Self.visibleTagSourceValues)
        let notRejectedPredicate = NSPredicate(format: "rejectedAt == nil")
        let recentPredicate = NSPredicate(format: "assignedAt >= %@", cutoff as NSDate)
        let thoughtAlivePredicate = NSPredicate(format: "thought.deletedAt == nil")
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            sourcePredicate, notRejectedPredicate, recentPredicate, thoughtAlivePredicate
        ])

        let assignments = try context.fetch(request)
        var stats: [String: (display: String, thoughtIds: Set<UUID>)] = [:]
        for assignment in assignments {
            guard let tagName = assignment.tag?.name,
                  let thoughtId = assignment.thought?.id else { continue }
            let leaf = ThoughtTagNormalizer.lastSegment(tagName)
            guard !leaf.isEmpty else { continue }
            let key = ThoughtTagNormalizer.key(leaf)
            var entry = stats[key] ?? (display: leaf, thoughtIds: [])
            entry.thoughtIds.insert(thoughtId)
            stats[key] = entry
        }
        return stats
            .sorted { lhs, rhs in
                lhs.value.thoughtIds.count != rhs.value.thoughtIds.count
                    ? lhs.value.thoughtIds.count > rhs.value.thoughtIds.count
                    : lhs.key < rhs.key
            }
            .prefix(maxCount)
            .map { $0.value.display }
    }

    // MARK: - 跨观点收敛候选（P2.2，thought_tag_convergence 输入收集）

    /// 收敛候选观点（带可见标签，供 thought_tag_convergence 调用）
    struct ConvergenceCandidate: Identifiable {
        /// thought id
        let id: UUID
        /// 观点内容（原文，调用前由 Job 截断）
        let summary: String
        /// 该观点的 .ai/.confirmedAI 标签名
        let tags: [String]
    }

    /// 取参与跨观点收敛的候选观点：带未拒绝的可见标签、未 softDeleted/archived
    /// - Parameter maxCount: 最多取多少条（控制 prompt 体积）
    /// - Note: 走 ThoughtTagAssignment（SUBQUERY 保证 source+rejectedAt 同一 assignment），不走 Thought.tags；
    ///   「不参与 AI」标签的想法整体不进收敛（2026-10-21 标签级 AI 排除）
    func fetchConvergenceCandidates(maxCount: Int = 200) throws -> [ConvergenceCandidate] {
        let request = Thought.fetchRequest()
        let assignmentPredicate = NSPredicate(
            format: "SUBQUERY(tagAssignments, $a, $a.source IN %@ AND $a.rejectedAt == nil).@count > 0",
            Self.visibleTagSourceValues
        )
        let deletePredicate = NSPredicate(format: "deletedAt == nil AND isArchived == NO")
        let classificationPredicate = NSPredicate(
            format: "SUBQUERY(topics, $topic, $topic.status == %@).@count == 0",
            Topic.TopicStatus.classification.rawValue
        )
        request.predicate = ThoughtAIAudience.aiVisible(NSCompoundPredicate(
            andPredicateWithSubpredicates: [assignmentPredicate, deletePredicate, classificationPredicate]
        ))
        request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: false)]
        request.fetchLimit = max(0, maxCount)

        // 主题发现只观察当前分类维度下仍未归类的想法，避免历史 Topic 反复参与聚类。
        // 条件必须在 fetchLimit 前由持久层过滤，否则最近的已分类数据会挤掉真正候选。
        let thoughts = Self.deduplicatingCopies(try context.fetch(request))
        return thoughts.compactMap { thought in
            let assignments = thought.tagAssignments as? Set<ThoughtTagAssignment> ?? []
            let tags = assignments
                .filter { assignment in
                    let src = assignment.source
                    return Self.visibleTagSourceValues.contains(src) && assignment.rejectedAt == nil
                }
                .compactMap { $0.tag?.name }
                .map { ThoughtTagNormalizer.displayName($0) }
                .filter { !$0.isEmpty }
            guard !tags.isEmpty else { return nil }
            return ConvergenceCandidate(id: thought.id, summary: thought.content, tags: tags)
        }
    }

    /// 拒绝（删除）AI 标签：将 source 改为 rejectedAI
    /// - Parameter assignmentId: 分配 ID
    func rejectTagAssignment(assignmentId: UUID) throws {
        let request = ThoughtTagAssignment.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", assignmentId as CVarArg)
        request.fetchLimit = 1

        guard let assignment = try context.fetch(request).first else {
            throw ThoughtError.notFound
        }

        assignment.source = ThoughtTagAssignment.Source.rejectedAI.rawValue
        assignment.rejectedAt = Date()

        try context.save()
    }

    /// 确认 AI 标签：将 source 从 ai 改为 confirmedAI
    /// - Parameter assignmentId: 分配 ID
    func confirmTagAssignment(assignmentId: UUID) throws {
        let request = ThoughtTagAssignment.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", assignmentId as CVarArg)
        request.fetchLimit = 1

        guard let assignment = try context.fetch(request).first else {
            throw ThoughtError.notFound
        }

        assignment.source = ThoughtTagAssignment.Source.confirmedAI.rawValue

        try context.save()
    }

    // MARK: - Backfill

    /// 首次启动时将旧 Thought.tags 关系转为 ThoughtTagAssignment
    /// 只执行一次（UserDefaults flag 控制）
    func backfillTagAssignmentsIfNeeded() {
        let flagKey = Self.backfillFlagKey
        guard !UserDefaults.standard.bool(forKey: flagKey) else { return }

        logger.info("开始 backfill ThoughtTagAssignment...")

        do {
            let request = Thought.fetchRequest()
            // 包括软删除/归档的，确保数据完整
            let allThoughts = Self.deduplicatingCopies(try context.fetch(request))
            var totalAssignments = 0

            for thought in allThoughts {
                guard let tags = thought.tags as? Set<ThoughtTag> else { continue }

                for tag in tags {
                    createAssignmentInternal(
                        thought: thought,
                        tag: tag,
                        source: .manual,
                        confidence: 1.0
                    )
                    totalAssignments += 1
                }

                // 所有旧想法标记为 unprocessed（不自动入队）
                thought.organizedStatus = "unprocessed"
            }

            try context.save()
            UserDefaults.standard.set(true, forKey: flagKey)
            logger.info("Backfill 完成：\(totalAssignments) 条 assignment，\(allThoughts.count) 条想法标记为 unprocessed")
        } catch {
            logger.error("Backfill 失败：\(error.localizedDescription)")
        }
    }

    /// 归一化并合并历史标签，修复 "#AI能力" / " AI能力 " / "AI能力" 被当成多个标签的问题。
    /// 幂等：每次启动可安全执行，数据量小，用 viewContext 同步合并即可。
    func normalizeExistingTags() {
        do {
            let request = ThoughtTag.fetchRequest()
            let tags = try context.fetch(request)
            var keepers: [String: ThoughtTag] = [:]
            var mergedCount = 0

            for tag in tags {
                let displayName = ThoughtTagNormalizer.displayName(tag.name)
                guard !displayName.isEmpty else { continue }
                let key = ThoughtTagNormalizer.key(displayName)

                if let keeper = keepers[key], keeper != tag {
                    if let thoughts = tag.thoughts as? Set<Thought> {
                        keeper.addThoughts(thoughts)
                    }
                    if let assignments = tag.assignments as? Set<ThoughtTagAssignment> {
                        for assignment in assignments {
                            assignment.tag = keeper
                        }
                    }
                    if let topics = tag.associatedTopics as? Set<Topic> {
                        keeper.addAssociatedTopics(topics)
                    }
                    keeper.usageCount = max(keeper.usageCount, tag.usageCount)
                    context.delete(tag)
                    mergedCount += 1
                } else {
                    if tag.name != displayName {
                        tag.name = displayName
                    }
                    keepers[key] = tag
                }
            }

            if context.hasChanges {
                try context.save()
                logger.info("历史标签归一化完成，合并 \(mergedCount) 个重复标签")
            }
        } catch {
            logger.error("历史标签归一化失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Organization Status Operations

    /// 更新想法的整理状态
    /// - Parameters:
    ///   - thoughtId: 想法 ID
    ///   - status: 新状态
    func updateOrganizedStatus(thoughtId: UUID, status: String) throws {
        guard let thought = try fetchByIdInternal(thoughtId) else {
            throw ThoughtError.notFound
        }
        thought.organizedStatus = status

        // 进入 processing 时记录开始时间
        if status == "processing" {
            thought.organizationStartedAt = Date()
        }
        // 离开 processing 时清空开始时间
        if status != "processing" {
            thought.organizationStartedAt = nil
        }

        try context.save()
    }

    /// 恢复 processing 超时的想法。
    /// - coldStart: 冷启动路径传 true——新进程不可能有存活请求，processing 一律恢复；
    ///   否则「整理中被杀 + 5 分钟内重启 + 前台连续使用（无前后台/网络切换）」的想法
    ///   会永久卡「整理中」。非冷启动（前台切换/网络恢复沿）保留 5 分钟保护，避免误杀进行中的请求。
    func recoverStaleProcessingThoughts(coldStart: Bool = false) {
        let request = Thought.fetchRequest()
        if coldStart {
            request.predicate = NSPredicate(format: "organizedStatus == 'processing'")
        } else {
            let fiveMinutesAgo = Date().addingTimeInterval(-5 * 60)
            request.predicate = NSPredicate(
                format: "organizedStatus == 'processing' AND organizationStartedAt < %@",
                fiveMinutesAgo as CVarArg
            )
        }

        do {
            let staleThoughts = try context.fetch(request)
            for thought in staleThoughts {
                thought.organizedStatus = "pending"
                thought.organizationStartedAt = nil
                logger.info("恢复 processing 超时想法：\(thought.id)")
            }
            if !staleThoughts.isEmpty {
                try context.save()
            }
        } catch {
            logger.error("恢复 processing 超时想法失败：\(error.localizedDescription)")
        }
    }

    /// 获取待整理的想法队列（App 启动时重建队列）
    /// - Returns: 待整理的 thoughtId 列表（按 createdAt 升序）
    func fetchPendingThoughtIds() throws -> [UUID] {
        let currentDeviceId = HoloBackendDeviceIdentity.shared.deviceId

        let request = Thought.fetchRequest()
        request.predicate = NSPredicate(
            format: "organizedStatus == 'pending' AND createdDeviceId == %@ AND deletedAt == nil AND isArchived == NO",
            currentDeviceId as CVarArg
        )
        request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: true)]

        return try context.fetch(request).map { $0.id }
    }

    // MARK: - Batch Organization Operations

    /// 终态状态集合：这些状态的想法不再纳入「自动整理」批量范围
    /// 用「排除终态」写法，使 nil/空字符串等脏值也被纳入（安全方向）
    private static let terminalOrganizedStatuses = ThoughtAIClassificationPolicy.manualBatchTerminalStatuses

    /// 获取所有未整理的想法 ID（排除终态，含 nil/空字符串等脏值）
    /// 用于「自动整理」批量入口，按 createdAt 升序（老想法先整理）
    /// - Returns: 未整理的 thoughtId 列表
    func fetchUnprocessedThoughtIds() throws -> [UUID] {
        let request = Thought.fetchRequest()
        // 不按 createdDeviceId 过滤：批量整理是本地补标签操作，
        // 老想法（createdDeviceId 为 nil 或旧 deviceId）都应纳入；已 organized 的无论哪台设备都会被排除，不会重复
        // 预置欢迎笔记不算待整理内容（disabled 本就在批量范围内，这里显式排除防误捞）
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(
                format: "NOT (organizedStatus IN %@) AND deletedAt == nil AND isArchived == NO",
                Self.terminalOrganizedStatuses as CVarArg
            ),
            WelcomeNoteSeed.exclusionPredicate
        ])
        request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: true)]

        return try context.fetch(request).map { $0.id }
    }

    /// 统计未整理的想法数量（chip 徽章用，轻量 count 查询，不全量 fetch）
    /// - Returns: 未整理数量
    func countUnprocessed() throws -> Int {
        let request = Thought.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(
                format: "NOT (organizedStatus IN %@) AND deletedAt == nil AND isArchived == NO",
                Self.terminalOrganizedStatuses as CVarArg
            ),
            WelcomeNoteSeed.exclusionPredicate
        ])

        return try context.count(for: request)
    }

    /// 批量将想法标记为 pending（供「自动整理」入队前调用）
    /// 使用普通 fetch + 改属性 + save，保证 viewContext 后续读一致（不用 NSBatchUpdateRequest）
    /// - Parameter thoughtIds: 待标记的想法 ID 列表
    func markBatchPending(thoughtIds: [UUID]) throws {
        guard !thoughtIds.isEmpty else { return }

        let request = Thought.fetchRequest()
        request.predicate = NSPredicate(format: "id IN %@", thoughtIds as CVarArg)
        request.fetchLimit = thoughtIds.count

        let thoughts = try context.fetch(request)
        for thought in thoughts {
            thought.organizedStatus = "pending"
            thought.organizationStartedAt = nil
        }
        try context.save()
        logger.info("批量标记 pending：\(thoughts.count)/\(thoughtIds.count) 条")
    }

    // MARK: - Aggregation

    /// 指定时间范围内的想法总数（AI 专用聚合：排除「不参与 AI」标签的想法——连条数都不给 AI）
    func getThoughtCount(from start: Date, to end: Date) -> Int {
        let request = Thought.fetchRequest()
        request.predicate = ThoughtAIAudience.aiVisible(basePredicate(from: start, to: end))
        return (try? context.count(for: request)) ?? 0
    }

    /// 按天统计想法数量，返回 [yyyy-MM-dd: count]
    /// - Parameter aiVisibleOnly: AI 通道调用方传 true（排除「不参与 AI」标签的想法）；
    ///   周观察等用户界面保持默认 false——用户自己看的计数照常包含全部想法
    func getThoughtCountByDay(from start: Date, to end: Date, aiVisibleOnly: Bool = false) -> [String: Int] {
        let request = Thought.fetchRequest()
        let base = basePredicate(from: start, to: end)
        request.predicate = aiVisibleOnly ? ThoughtAIAudience.aiVisible(base) : base

        guard let thoughts = try? Self.deduplicatingCopies(context.fetch(request)) else { return [:] }

        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "zh_CN")
        dateFormatter.dateFormat = "yyyy-MM-dd"

        var counts: [String: Int] = [:]
        for thought in thoughts {
            let key = dateFormatter.string(from: thought.createdAt)
            counts[key, default: 0] += 1
        }
        return counts
    }

    /// 指定时间范围内的心情分布（跳过 mood 为 nil 的记录；AI 专用聚合，排除不参与 AI 的想法）
    func getMoodDistribution(from start: Date, to end: Date) -> [String: Int] {
        let request = Thought.fetchRequest()
        request.predicate = ThoughtAIAudience.aiVisible(basePredicate(from: start, to: end))

        guard let thoughts = try? Self.deduplicatingCopies(context.fetch(request)) else {
            logger.error("获取心情分布失败")
            return [:]
        }

        var distribution: [String: Int] = [:]
        for thought in thoughts {
            guard let mood = thought.mood else { continue }
            distribution[mood, default: 0] += 1
        }
        return distribution
    }

    /// 指定时间范围内的热门标签（按关联想法数排序；AI 专用聚合，排除不参与 AI 的想法）
    /// v1a 继续读 thought.tags（双写保证数据一致）
    func getTopTags(from start: Date, to end: Date, limit: Int) -> [ThoughtTag] {
        let request = Thought.fetchRequest()
        request.predicate = ThoughtAIAudience.aiVisible(basePredicate(from: start, to: end))

        guard let thoughts = try? Self.deduplicatingCopies(context.fetch(request)), !thoughts.isEmpty else { return [] }

        var tagCounts: [ThoughtTag: Int] = [:]
        for thought in thoughts {
            guard let tags = thought.tags as? Set<ThoughtTag> else { continue }
            for tag in tags {
                tagCounts[tag, default: 0] += 1
            }
        }

        return tagCounts
            .sorted { $0.value > $1.value }
            .prefix(limit)
            .map { $0.key }
    }

    /// 指定时间范围内的想法原文截取（每篇 ≤200 字，按创建时间倒序；AI 专用，排除不参与 AI 的想法）
    func getThoughtTexts(from start: Date, to end: Date, limit: Int) -> [String] {
        let request = Thought.fetchRequest()
        let datePredicate = ThoughtAIAudience.aiVisible(basePredicate(from: start, to: end))
        let contentPredicate = NSPredicate(format: "content != ''")
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [datePredicate, contentPredicate])
        request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: false)]
        request.fetchLimit = limit

        guard let thoughts = try? Self.deduplicatingCopies(context.fetch(request)) else { return [] }

        return thoughts.compactMap { thought in
            if thought.content.isEmpty { return nil }
            return String(thought.content.prefix(200))
        }
    }

    // MARK: - AI 分析范围（标签级 AI 排除，2026-10-21 方案）

    /// 「AI 分析范围」子页的标签行数据
    struct AIScopeTagInfo: Identifiable {
        let id: UUID
        let tag: ThoughtTag
        /// 用户关联（manual/inline/confirmedAI）想法数，与排除判定同口径
        let userThoughtCount: Int

        init(tag: ThoughtTag, userThoughtCount: Int) {
            self.id = tag.id
            self.tag = tag
            self.userThoughtCount = userThoughtCount
        }
    }

    /// 「AI 分析范围」子页数据源：用户标签 + 用户关联想法数，按关联数降序。
    /// 纯 AI 标签（无任何用户关联）不提供——排除判定只认用户关联，给了开关也永不生效。
    func fetchUserTagsForAIScope() -> [AIScopeTagInfo] {
        let request = ThoughtTag.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil")
        let tags = DuplicateRowFilter.deduplicatingCopies((try? context.fetch(request)) ?? [])
        let userSources = ThoughtAIAudience.userAssociationSources
        return tags.renderable.compactMap { tag -> AIScopeTagInfo? in
            let assignments = (tag.assignments as? Set<ThoughtTagAssignment>) ?? []
            var thoughtIDs = Set<UUID>()
            for assignment in assignments
            where assignment.rejectedAt == nil && userSources.contains(assignment.source) {
                if let id = assignment.thought?.id { thoughtIDs.insert(id) }
            }
            let isUserTag = tag.indexKind == "user"
            guard !thoughtIDs.isEmpty || isUserTag else { return nil }
            return AIScopeTagInfo(tag: tag, userThoughtCount: thoughtIDs.count)
        }
        .sorted { lhs, rhs in
            lhs.userThoughtCount == rhs.userThoughtCount
                ? lhs.tag.name < rhs.tag.name
                : lhs.userThoughtCount > rhs.userThoughtCount
        }
    }

    /// 当前命中「不参与 AI」标签的想法数（按想法去重；「AI 分析范围」摘要卡用）。
    /// 这是给用户看的反馈数字，不属于 AI 通道数据。
    func countExcludedThoughts() -> Int {
        let request = Thought.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "deletedAt == nil AND isArchived == NO"),
            NSCompoundPredicate(notPredicateWithSubpredicate: ThoughtAIAudience.aiVisiblePredicate()),
        ])
        return (try? context.count(for: request)) ?? 0
    }

    /// 已开启排除的标签数（想法设置页入口行右侧值，轻量 count）
    func countExcludedTags() -> Int {
        let request = ThoughtTag.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil AND excludeFromAI == YES")
        return (try? context.count(for: request)) ?? 0
    }

    /// 获取最近的标签样例（用于 AI prompt 的 existingTagExamples 变量）
    /// - Parameter limit: 数量限制
    /// - Returns: 标签名称数组（按 usageCount 降序）
    func getRecentTagNames(limit: Int = 20) -> [String] {
        let request = ThoughtTag.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil")
        request.sortDescriptors = [NSSortDescriptor(key: "usageCount", ascending: false)]
        request.fetchLimit = limit

        return (try? context.fetch(request).map { $0.name }) ?? []
    }

    // MARK: - Settings Keys

    /// 自动整理开关的 UserDefaults key
    static let autoOrganizationEnabledKey = ThoughtAIClassificationPolicy.isEnabledKey

    // MARK: - Private Helpers

    /// 构建 base predicate（排除已删除/归档，可选日期范围）
    private func basePredicate(from startDate: Date?, to endDate: Date?) -> NSPredicate {
        var predicates: [NSPredicate] = [
            NSPredicate(format: "deletedAt == nil AND isArchived == NO"),
            // 预置欢迎笔记不进任何统计聚合（计数/心情分布/热门标签/原文截取）
            WelcomeNoteSeed.exclusionPredicate
        ]
        if let start = startDate {
            predicates.append(NSPredicate(format: "createdAt >= %@", start as CVarArg))
        }
        if let end = endDate {
            predicates.append(NSPredicate(format: "createdAt <= %@", end as CVarArg))
        }
        return NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
    }

    /// 内部创建 ThoughtTagAssignment（不调用 context.save，由调用方统一 save）。
    /// internal：EditorCommit 扩展的标签差异同步复用同一套去重口径。
    func createAssignmentInternal(
        thought: Thought,
        tag: ThoughtTag,
        source: ThoughtTagAssignment.Source,
        confidence: Double
    ) {
        // 去重：同一条想法同一标签不需要同时存在手动和 AI 两套身份。
        // 高优先级来源（manual/inline）出现时，后续 AI 同名建议直接视为已覆盖。
        let normalizedTagKey = ThoughtTagNormalizer.key(tag.name)
        let sourceGroup: String
        switch source {
        case .manual, .inline:
            sourceGroup = "high_priority"
        case .confirmedAI, .ai:
            sourceGroup = "ai"
        case .rejectedAI:
            sourceGroup = "rejected"
        }

        if let existing = thought.tagAssignments as? Set<ThoughtTagAssignment> {
            let duplicateExists = existing.contains { assignment in
                guard let existingTag = assignment.tag else { return false }
                let sameTag = ThoughtTagNormalizer.key(existingTag.name) == normalizedTagKey
                guard sameTag else { return false }
                if source == .ai || source == .confirmedAI {
                    let existingSource = ThoughtTagAssignment.Source(rawValue: assignment.source)
                    if existingSource == .manual || existingSource == .inline || existingSource == .confirmedAI || existingSource == .ai {
                        return true
                    }
                }
                return resolveSourceGroup(assignment.source) == sourceGroup
            }
            if duplicateExists { return }
        }

        guard let assignment = NSEntityDescription.insertNewObject(
            forEntityName: "ThoughtTagAssignment",
            into: context
        ) as? ThoughtTagAssignment else {
            return
        }
        assignment.id = UUID()
        assignment.source = source.rawValue
        assignment.confidence = confidence
        assignment.assignedAt = Date()
        assignment.thought = thought
        assignment.tag = tag
    }

    /// 将 source 归类为来源组（用于去重判断）
    private func resolveSourceGroup(_ source: String) -> String {
        switch ThoughtTagAssignment.Source(rawValue: source) {
        case .manual, .inline: return "high_priority"
        case .confirmedAI, .ai: return "ai"
        case .rejectedAI: return "rejected"
        case .none: return "unknown"
        }
    }

    /// 可见标签来源（标签池/usageCount 统计口径），internal 供 TagManagement 扩展复用
    static let visibleTagSourceValues = [
        ThoughtTagAssignment.Source.manual.rawValue,
        ThoughtTagAssignment.Source.inline.rawValue,
        ThoughtTagAssignment.Source.ai.rawValue,
        ThoughtTagAssignment.Source.confirmedAI.rawValue
    ]
}

// MARK: - Error Types

/// 观点模块错误类型
enum ThoughtError: LocalizedError {
    case notFound
    case tagInUse
    case tagNameEmpty
    case saveFailed
    case unknown(Error)

    var errorDescription: String? {
        switch self {
        case .notFound:
            return "想法不存在"
        case .tagInUse:
            return "标签正在使用中，无法删除"
        case .tagNameEmpty:
            return "标签名不能为空"
        case .saveFailed:
            return "保存失败"
        case .unknown(let error):
            return "未知错误：\(error.localizedDescription)"
        }
    }
}

extension ThoughtError: Equatable {
    static func == (lhs: ThoughtError, rhs: ThoughtError) -> Bool {
        switch (lhs, rhs) {
        case (.notFound, .notFound), (.tagInUse, .tagInUse), (.tagNameEmpty, .tagNameEmpty), (.saveFailed, .saveFailed):
            return true
        case (.unknown(let l), .unknown(let r)):
            return l.localizedDescription == r.localizedDescription
        default:
            return false
        }
    }
}

// MARK: - Sort Options

/// 排序选项
enum ThoughtSortOption {
    case createdAtDescending      // 创建时间倒序
    case createdAtAscending       // 创建时间正序
    case updatedAtDescending      // 更新时间倒序
    case mood                     // 按心情排序
}

// MARK: - Filters

/// 筛选条件
struct ThoughtFilters {
    var mood: String?
    var startDate: Date?
    var endDate: Date?
    var tags: [String]?
    /// P1（FR-10）：整理状态筛选
    var organizationState: OrganizationStateFilter? = nil
}

/// P1：整理状态筛选项（未选时不筛）
enum OrganizationStateFilter: String, CaseIterable {
    case pendingConfirmation = "待确认"
    case unclassified = "未归类"
    case failed = "整理失败"
}
