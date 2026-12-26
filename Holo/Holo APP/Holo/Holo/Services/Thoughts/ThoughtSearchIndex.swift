//
//  ThoughtSearchIndex.swift
//  Holo
//
//  想法模块万级数据后台轻量搜索投影与版本化检索引擎（iOS / iPad / Mac 共享）
//
//  核心保证：
//  1. 独立后台 NSManagedObjectContext + 标量字典投影，绝不跨线程传托管对象；
//  2. 同步脏版本号 + 同代次合并构建 + 发布前版本闸门，杜绝旧快照覆盖新结果，读库失败绝不标为已加载空库；
//  3. 超过 maxIndexedRecords 容量上限时的降级分批扫描复用完全相同的范围/筛选/排序/语义/归档计数/聚合逻辑，
//     保证两条路径 100% 语义等价；
//  4. 聚合返回完整范围的 totalCount、earliestCreatedAt、latestCreatedAt，避免主题计数与跨度随分页变化；
//  5. 预折叠匹配口径：仅做大小写折叠（.caseInsensitive，不误吞变音符号 café != cafe），
//     并对纯中文/数字/小写字符串走零拷贝快路径，大幅降低快照构建开销；
//  6. 提供可单测的 ThoughtSearchSessionController 管理版本号、任务取消与晚到结果丢弃。
//

import CoreData
import Foundation
import OSLog
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 搜索范围与请求值类型（Sendable，跨线程安全）

/// 与 ThoughtListView.DrawerNode / Mac ThoughtBrowseScope 对应的跨线程值类型范围
nonisolated enum ThoughtSearchScope: Equatable, Sendable {
    case all
    case unclassified
    case aiTag(String)
    case userTag(String)
    case topic(UUID)
    case archived
}

/// 与 ThoughtFilters 对应的跨线程值类型筛选条件
nonisolated struct ThoughtSearchFilterSpec: Equatable, Sendable {
    let mood: String?
    let startDate: Date?
    let endDate: Date?
    let organizationStateRaw: String?

    init(
        mood: String? = nil,
        startDate: Date? = nil,
        endDate: Date? = nil,
        organizationStateRaw: String? = nil
    ) {
        self.mood = mood
        self.startDate = startDate
        self.endDate = endDate
        self.organizationStateRaw = organizationStateRaw
    }

    var isEmpty: Bool {
        mood == nil && startDate == nil && endDate == nil && organizationStateRaw == nil
    }
}

/// 与 ThoughtSortOption 对应的跨线程排序选项
nonisolated enum ThoughtSearchSortOrder: Equatable, Sendable {
    case createdAtDescending
    case createdAtAscending
    case updatedAtDescending
    case mood
}

/// 一次完整的后台搜索请求
nonisolated struct ThoughtSearchRequest: Sendable {
    let queryVersion: UInt64
    let query: String
    let scope: ThoughtSearchScope
    let selectedTagName: String?
    let filters: ThoughtSearchFilterSpec?
    let sortOrder: ThoughtSearchSortOrder
    let semanticHits: [UUID: Float]
    let recognizedTagKeys: Set<String>
    let topicConfirmationThreshold: Double

    init(
        queryVersion: UInt64 = 0,
        query: String,
        scope: ThoughtSearchScope = .all,
        selectedTagName: String? = nil,
        filters: ThoughtSearchFilterSpec? = nil,
        sortOrder: ThoughtSearchSortOrder = .createdAtDescending,
        semanticHits: [UUID: Float] = [:],
        recognizedTagKeys: Set<String> = [],
        topicConfirmationThreshold: Double = 0.75
    ) {
        self.queryVersion = queryVersion
        self.query = query
        self.scope = scope
        self.selectedTagName = selectedTagName
        self.filters = filters
        self.sortOrder = sortOrder
        self.semanticHits = semanticHits
        self.recognizedTagKeys = recognizedTagKeys
        self.topicConfirmationThreshold = topicConfirmationThreshold
    }
}

/// 后台搜索结果（仅传递稳定 UUID 与完整范围统计，绝不传 NSManagedObject）
nonisolated struct ThoughtSearchResult: Equatable, Sendable {
    let queryVersion: UInt64
    let matchedIDs: [UUID]
    let keywordMatchCount: Int
    let archivedMatchCount: Int
    let totalCount: Int
    let earliestCreatedAt: Date?
    let latestCreatedAt: Date?
    let elapsedMs: Double
}

// MARK: - 轻量内存快照记录

nonisolated struct ThoughtSearchRecord: Sendable {
    let id: UUID
    let createdAt: Date
    let updatedAt: Date
    let isArchived: Bool
    let mood: String?
    let organizedStatus: String
    let topicConfidence: Double
    let content: String
    /// 兼容镜像标签名（对应旧 thought.tagArray.map(\.name)）
    let manualTagNames: [String]
    /// V2 有效 AI 标签名（confirmedAI + 校验通过的 active V2 ai）
    let visibleAITagNames: [String]
    /// 所有参与关键词搜索的标签名（manualTagNames + visibleAITagNames 去重）
    let searchableTagNames: [String]
    /// 正文是否确认安全走纯 ASCII/CJK 字面快路径（不含任何需要 locale/Unicode 规范化或跨字符大小写映射的字符）
    let isFastContent: Bool
    /// 快路径正文（仅当 isFastContent 为 true 时有效：ASCII A-Z 转小写，零 Foundation 开销）
    let fastContentLowercased: String
    /// 各标签对应的快路径标记与小写值（与 searchableTagNames 一一对应）
    let tagFastFlags: [Bool]
    let fastTagsLowercased: [String]
    /// 物理行号（来自 Core Data objectID URI 的真实 Z_PK，供降级跨批去重裁决最小行号副本）
    let physicalRowNumber: Int
    /// 侧栏 #标签 全路径 key 集合（manual/inline/confirmedAI + 兼容 tags）
    let userTagPathKeys: [String]
    /// 有效主题 ID 集合（ThoughtTopicLink 投影优先，兼容旧 Thought.topics）
    let effectiveTopicIDs: Set<UUID>
    /// 是否属于任一有效分类主题（未归类筛选口径）
    let hasClassificationTopic: Bool
    /// 是否属于任一非 hidden/merged 的有效主题（hasActiveTopic 口径）
    let hasActiveTopic: Bool
}

// MARK: - 快照构建结果（区分正常索引、超容量降级与读取错误）

nonisolated enum ThoughtSnapshotBuildOutcome: Sendable {
    case indexed([ThoughtSearchRecord])
    case exceedsCapacity
}

// MARK: - 后台轻量搜索索引 Actor

actor ThoughtSearchIndex {

    static let shared = ThoughtSearchIndex()

    /// 默认硬容量保护：超过此规模不常驻全量内存快照，改为后台分批全语义扫描
    static let defaultMaxIndexedRecords = 150_000

    private let logger = Logger(subsystem: "com.holo.app", category: "ThoughtSearchIndex")
    private let containerProvider: @Sendable () -> NSPersistentContainer
    private let maxIndexedRecords: Int
    /// 可注入自定义快照构建器（仅用于故障注入、乱序并发测试）
    private let customSnapshotBuilder: (@Sendable (UInt64) async throws -> ThoughtSnapshotBuildOutcome)?

    private var records: [ThoughtSearchRecord] = []
    private var isLoaded = false
    private var isCapacityFallback = false
    private var builtGeneration: UInt64 = 0
    private var lastBuildMs: Double = 0
    private var observersInstalled = false
    private var inFlightBuild: (generation: UInt64, task: Task<ThoughtSnapshotBuildOutcome, Error>)?

    /// 同步脏版本号：通知到达或写入完成时在任意线程同步递增，
    /// 彻底消除「写入后紧跟搜索时异步 markDirty 尚未执行」的竞态。
    private let generationLock = NSLock()
    private nonisolated(unsafe) var dirtyGeneration: UInt64 = 1

    init(
        container: NSPersistentContainer? = nil,
        maxIndexedRecords: Int = defaultMaxIndexedRecords,
        snapshotBuilder: (@Sendable (UInt64) async throws -> ThoughtSnapshotBuildOutcome)? = nil
    ) {
        if let container {
            self.containerProvider = { container }
        } else {
            self.containerProvider = { CoreDataStack.shared.persistentContainer }
        }
        self.maxIndexedRecords = maxIndexedRecords
        self.customSnapshotBuilder = snapshotBuilder
    }

    private nonisolated func currentDirtyGeneration() -> UInt64 {
        generationLock.lock()
        let val = dirtyGeneration
        generationLock.unlock()
        return val
    }

    /// 任意线程同步标脏（立即生效，无需 await）
    nonisolated func invalidateSync() {
        generationLock.lock()
        dirtyGeneration &+= 1
        generationLock.unlock()
    }

    /// 供 App 层安装数据变更与内存警告监听（幂等）
    func installObserversIfNeeded() {
        guard !observersInstalled else { return }
        observersInstalled = true
        let center = NotificationCenter.default
        center.addObserver(forName: .thoughtDataDidChange, object: nil, queue: nil) { [weak self] _ in
            self?.invalidateSync()
        }
        center.addObserver(forName: .holoCloudDataDidSync, object: nil, queue: nil) { [weak self] _ in
            self?.invalidateSync()
        }
        center.addObserver(forName: .NSManagedObjectContextDidSave, object: nil, queue: nil) { [weak self] note in
            guard let self, Self.saveAffectsThoughtEntities(note) else { return }
            self.invalidateSync()
        }
        #if canImport(UIKit)
        center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            Task { await self.evictCache() }
        }
        #endif
    }

    private static nonisolated func saveAffectsThoughtEntities(_ note: Notification) -> Bool {
        let watchedEntities: Set<String> = ["Thought", "ThoughtTag", "ThoughtTagAssignment", "Topic", "ThoughtTopicLink"]
        for key in [NSInsertedObjectsKey, NSUpdatedObjectsKey, NSDeletedObjectsKey] {
            if let objects = note.userInfo?[key] as? Set<NSManagedObject> {
                for obj in objects {
                    if let name = obj.entity.name, watchedEntities.contains(name) {
                        return true
                    }
                }
            }
        }
        return false
    }

    /// 标记快照过期（数据增删改/云同步后调用）
    func markDirty() {
        invalidateSync()
    }

    /// 释放内存快照（内存警告或离开想法模块闲置释放）
    func evictCache() {
        inFlightBuild?.task.cancel()
        inFlightBuild = nil
        records.removeAll(keepingCapacity: false)
        isLoaded = false
        isCapacityFallback = false
        invalidateSync()
    }

    /// 当前快照记录数（测试与诊断用）
    func cachedRecordCount() -> Int {
        records.count
    }

    /// 当前快照是否处于已加载可用状态（测试用）
    func hasLoadedSnapshot() -> Bool {
        isLoaded
    }

    /// 最近一次快照构建耗时（毫秒）
    func lastBuildDurationMs() -> Double {
        lastBuildMs
    }

    /// 静默预热快照（进入想法页后后台调用，不阻塞首屏）
    func warmUpIfNeeded() async {
        installObserversIfNeeded()
        _ = await ensureFreshSnapshot()
    }

    /// 后台异步读取用户认可标签名（避免在主线程对 60,000 条 assignment 跑 SUBQUERY）
    func fetchUserRecognizedTagNamesAsync(limit: Int = 60) async -> [String] {
        let container = containerProvider()
        let bgContext = container.newBackgroundContext()
        bgContext.undoManager = nil
        return await bgContext.perform {
            let repo = ThoughtRepository(context: bgContext)
            return repo.fetchUserRecognizedTagNames(limit: limit)
        }
    }

    /// 执行一次版本化后台搜索
    func search(_ request: ThoughtSearchRequest) async -> ThoughtSearchResult {
        let t0 = ProcessInfo.processInfo.systemUptime
        if Task.isCancelled {
            return Self.emptyResult(queryVersion: request.queryVersion)
        }

        let ready = await ensureFreshSnapshot()
        if Task.isCancelled {
            return Self.emptyResult(queryVersion: request.queryVersion)
        }

        if !ready {
            // 读取失败或超容量时，走完整语义的后台分批降级查询，不把错误当空库缓存
            return await fallbackBatchedSearch(request, startTime: t0)
        }

        return Self.evaluateSearch(
            records: records,
            request: request,
            startTime: t0
        )
    }

    // MARK: - 快照构建（同版本合并 + 发布前版本校验 + 不吞错）

    /// 确保快照与当前 dirtyGeneration 一致。返回 true 表示内存快照可用，false 表示应走降级路径。
    private func ensureFreshSnapshot() async -> Bool {
        // 最多重试 3 轮以应对构建期间的并发写入
        for _ in 0..<3 {
            let targetGen = currentDirtyGeneration()
            if builtGeneration == targetGen {
                if isLoaded { return true }
                if isCapacityFallback { return false }
            }

            let buildTask: Task<ThoughtSnapshotBuildOutcome, Error>
            if let existing = inFlightBuild, existing.generation == targetGen {
                buildTask = existing.task
            } else {
                let container = containerProvider()
                let limit = maxIndexedRecords
                let custom = customSnapshotBuilder
                let task = Task<ThoughtSnapshotBuildOutcome, Error>(priority: .utility) {
                    if let custom {
                        return try await custom(targetGen)
                    }
                    let bgContext = container.newBackgroundContext()
                    bgContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
                    bgContext.undoManager = nil
                    return try await bgContext.perform {
                        try Self.buildSnapshotSync(in: bgContext, maxRecords: limit)
                    }
                }
                inFlightBuild = (targetGen, task)
                buildTask = task
            }

            let t0 = ProcessInfo.processInfo.systemUptime
            do {
                let outcome = try await buildTask.value
                if inFlightBuild?.generation == targetGen {
                    inFlightBuild = nil
                }

                // 发布前严格版本校验：若构建期间发生了新写入或驱逐，丢弃过期产物并重跑
                let latestGen = currentDirtyGeneration()
                if latestGen != targetGen {
                    continue
                }
                // 防止乱序旧代次覆盖新代次
                if builtGeneration > targetGen {
                    return isLoaded
                }

                switch outcome {
                case .indexed(let built):
                    records = built
                    isLoaded = true
                    isCapacityFallback = false
                    builtGeneration = targetGen
                    lastBuildMs = (ProcessInfo.processInfo.systemUptime - t0) * 1000.0
                    logger.debug("ThoughtSearchIndex 快照构建完成：\(built.count) 条，耗时 \(String(format: "%.1f", self.lastBuildMs))ms")
                    return true
                case .exceedsCapacity:
                    records.removeAll(keepingCapacity: false)
                    isLoaded = false
                    isCapacityFallback = true
                    builtGeneration = targetGen
                    return false
                }
            } catch {
                if inFlightBuild?.generation == targetGen {
                    inFlightBuild = nil
                }
                logger.error("ThoughtSearchIndex 快照构建失败，保持未加载以便下次重试：\(error.localizedDescription)")
                return false
            }
        }
        return isLoaded && builtGeneration == currentDirtyGeneration()
    }

    /// 批次构建结果：明确分离原始数据库读取行数与去重后的记录数组，
    /// 彻底避免页内存在同 ID 同步副本时因去重后 count < batchSize 而提前终止后续批次。
    private struct BatchBuildResult {
        let records: [ThoughtSearchRecord]
        let rawRowCount: Int
    }

    /// 在后台上下文中一次性以标量字典投影构建全部未软删想法的轻量搜索快照。
    /// 任何核心查询失败直接抛出错误，绝不把错误静默当成空库。
    private static nonisolated func buildSnapshotSync(
        in context: NSManagedObjectContext,
        maxRecords: Int
    ) throws -> ThoughtSnapshotBuildOutcome {
        let countReq = NSFetchRequest<NSNumber>(entityName: "Thought")
        countReq.predicate = NSPredicate(format: "deletedAt == nil")
        let totalCount = try context.count(for: countReq)
        if totalCount > maxRecords {
            return .exceedsCapacity
        }
        if totalCount == 0 {
            return .indexed([])
        }

        let built = try buildRecordsForBatch(in: context, predicate: NSPredicate(format: "deletedAt == nil"), offset: 0, limit: 0)
        return .indexed(built.records)
    }

    /// 读取指定谓词（与可选分页窗口）下的 ThoughtSearchRecord 批次。
    /// 内存快照构建与超容量分批降级共用同一套投影逻辑，确保 100% 语义等价。
    private static nonisolated func buildRecordsForBatch(
        in context: NSManagedObjectContext,
        predicate: NSPredicate,
        offset: Int,
        limit: Int
    ) throws -> BatchBuildResult {
        // 1. 标量字典投影读取 Thought（保留 objectID 用于同步副本最小物理行号裁决）
        let thoughtOIDExpr = NSExpressionDescription()
        thoughtOIDExpr.name = "oid"
        thoughtOIDExpr.expression = NSExpression.expressionForEvaluatedObject()
        thoughtOIDExpr.expressionResultType = .objectIDAttributeType

        let thoughtReq = NSFetchRequest<NSDictionary>(entityName: "Thought")
        thoughtReq.resultType = .dictionaryResultType
        thoughtReq.predicate = predicate
        thoughtReq.propertiesToFetch = [
            thoughtOIDExpr,
            "id", "content", "createdAt", "updatedAt",
            "isArchived", "mood", "organizedStatus", "topicConfidence"
        ]
        thoughtReq.sortDescriptors = [
            NSSortDescriptor(key: "createdAt", ascending: false),
            NSSortDescriptor(key: "id", ascending: true)
        ]
        if limit > 0 {
            thoughtReq.fetchOffset = offset
            thoughtReq.fetchLimit = limit
        }

        let rawThoughts = try context.fetch(thoughtReq)
        let rawRowCount = rawThoughts.count
        guard rawRowCount > 0 else { return BatchBuildResult(records: [], rawRowCount: 0) }

        struct RawThought {
            let oid: NSManagedObjectID
            let pk: Int
            let id: UUID
            let content: String
            let createdAt: Date
            let updatedAt: Date
            let isArchived: Bool
            let mood: String?
            let organizedStatus: String
            let topicConfidence: Double
        }

        var survivorByID: [UUID: RawThought] = [:]
        survivorByID.reserveCapacity(rawThoughts.count)
        var orderedIDs: [UUID] = []
        orderedIDs.reserveCapacity(rawThoughts.count)

        for row in rawThoughts {
            guard let oid = row["oid"] as? NSManagedObjectID,
                  let id = row["id"] as? UUID else { continue }
            let pk = physicalRowNumber(oid)
            let item = RawThought(
                oid: oid,
                pk: pk,
                id: id,
                content: (row["content"] as? String) ?? "",
                createdAt: (row["createdAt"] as? Date) ?? Date.distantPast,
                updatedAt: (row["updatedAt"] as? Date) ?? Date.distantPast,
                isArchived: (row["isArchived"] as? Bool) ?? false,
                mood: row["mood"] as? String,
                organizedStatus: (row["organizedStatus"] as? String) ?? "unprocessed",
                topicConfidence: (row["topicConfidence"] as? Double) ?? 0.0
            )
            if let existing = survivorByID[id] {
                if pk < existing.pk {
                    survivorByID[id] = item
                }
            } else {
                survivorByID[id] = item
                orderedIDs.append(id)
            }
        }

        let isScopedBatch = limit > 0
        let batchIDs = orderedIDs

        // 2. 标量字典投影读取有效 ThoughtTagAssignment
        let assignThoughtIDExpr = NSExpressionDescription()
        assignThoughtIDExpr.name = "thoughtID"
        assignThoughtIDExpr.expression = NSExpression(forKeyPath: "thought.id")
        assignThoughtIDExpr.expressionResultType = .UUIDAttributeType

        let assignTagNameExpr = NSExpressionDescription()
        assignTagNameExpr.name = "tagName"
        assignTagNameExpr.expression = NSExpression(forKeyPath: "tag.name")
        assignTagNameExpr.expressionResultType = .stringAttributeType

        let assignReq = NSFetchRequest<NSDictionary>(entityName: "ThoughtTagAssignment")
        assignReq.resultType = .dictionaryResultType
        if isScopedBatch {
            assignReq.predicate = NSPredicate(
                format: "rejectedAt == nil AND thought.deletedAt == nil AND tag.deletedAt == nil AND thought.id IN %@",
                batchIDs
            )
        } else {
            assignReq.predicate = NSPredicate(format: "rejectedAt == nil AND thought.deletedAt == nil AND tag.deletedAt == nil")
        }
        assignReq.propertiesToFetch = [
            assignThoughtIDExpr, assignTagNameExpr,
            "source", "indexVersion", "indexState", "basisTextHash"
        ]

        var manualTagsByThought: [UUID: [String]] = [:]
        var visibleAITagsByThought: [UUID: [String]] = [:]
        var userTagKeysByThought: [UUID: Set<String>] = [:]
        var contentHashCacheByThought: [UUID: String] = [:]

        let assignRows = try context.fetch(assignReq)
        let currentV2 = ThoughtTagIndexProjection.currentIndexVersion
        let activeState = ThoughtIndexState.active.rawValue

        for row in assignRows {
            guard let thoughtID = row["thoughtID"] as? UUID,
                  let tagName = row["tagName"] as? String,
                  !tagName.isEmpty,
                  let sourceRaw = row["source"] as? String,
                  let source = ThoughtTagAssignment.Source(rawValue: sourceRaw) else { continue }

            switch source {
            case .manual, .inline:
                manualTagsByThought[thoughtID, default: []].append(tagName)
                let pathKey = ThoughtTagNormalizer.key(ThoughtTagNormalizer.displayPath(tagName))
                if !pathKey.isEmpty {
                    userTagKeysByThought[thoughtID, default: []].insert(pathKey)
                }
            case .confirmedAI:
                visibleAITagsByThought[thoughtID, default: []].append(tagName)
                let pathKey = ThoughtTagNormalizer.key(ThoughtTagNormalizer.displayPath(tagName))
                if !pathKey.isEmpty {
                    userTagKeysByThought[thoughtID, default: []].insert(pathKey)
                }
            case .ai:
                let ver = (row["indexVersion"] as? Int16) ?? Int16((row["indexVersion"] as? Int) ?? 0)
                let state = row["indexState"] as? String
                guard ver == currentV2, state == activeState else { continue }
                guard let rawThought = survivorByID[thoughtID] else { continue }
                let currentHash: String
                if let cached = contentHashCacheByThought[thoughtID] {
                    currentHash = cached
                } else {
                    let computed = ThoughtTagIndexProjection.cachedTextHash(rawThought.content)
                    contentHashCacheByThought[thoughtID] = computed
                    currentHash = computed
                }
                if (row["basisTextHash"] as? String) == currentHash {
                    visibleAITagsByThought[thoughtID, default: []].append(tagName)
                }
            case .rejectedAI:
                continue
            }
        }

        // 3. 兼容仅写入旧关系 Thought.tags（无 assignment）的极少数遗留/测试记录
        let legacyTagThoughtReq = Thought.fetchRequest()
        if isScopedBatch {
            legacyTagThoughtReq.predicate = NSPredicate(
                format: "deletedAt == nil AND tags.@count > 0 AND tagAssignments.@count == 0 AND id IN %@",
                batchIDs
            )
        } else {
            legacyTagThoughtReq.predicate = NSPredicate(format: "deletedAt == nil AND tags.@count > 0 AND tagAssignments.@count == 0")
        }
        legacyTagThoughtReq.relationshipKeyPathsForPrefetching = ["tags"]
        legacyTagThoughtReq.fetchBatchSize = 200
        let legacyThoughts = try context.fetch(legacyTagThoughtReq)
        for t in legacyThoughts {
            let tid = t.id
            guard let tagSet = t.tags as? Set<ThoughtTag> else { continue }
            for tag in tagSet where tag.deletedAt == nil && !tag.name.isEmpty {
                let name = tag.name
                if !(manualTagsByThought[tid]?.contains(name) ?? false) {
                    manualTagsByThought[tid, default: []].append(name)
                }
                let pathKey = ThoughtTagNormalizer.key(ThoughtTagNormalizer.displayPath(name))
                if !pathKey.isEmpty {
                    userTagKeysByThought[tid, default: []].insert(pathKey)
                }
            }
        }

        // 4. 主题关系投影（Topic + ThoughtTopicLink）
        let topicReq = Topic.fetchRequest()
        topicReq.predicate = NSPredicate(format: "deletedAt == nil")
        var activeTopicStatusByID: [UUID: String] = [:]
        var legacyTopicsByThought: [UUID: Set<UUID>] = [:]
        var classificationTopicsByThought: [UUID: Bool] = [:]
        let topics = try context.fetch(topicReq)
        for topic in topics {
            activeTopicStatusByID[topic.id] = topic.status
            let isClassification = (topic.status == Topic.TopicStatus.classification.rawValue)
            if let linked = topic.thoughts as? Set<Thought> {
                for t in linked where t.deletedAt == nil {
                    guard survivorByID[t.id] != nil else { continue }
                    legacyTopicsByThought[t.id, default: []].insert(topic.id)
                    if isClassification {
                        classificationTopicsByThought[t.id] = true
                    }
                }
            }
        }

        var linkDecisionByThought: [UUID: [UUID: (rank: Int, isActive: Bool)]] = [:]
        if !topics.isEmpty {
            let linkThoughtIDExpr = NSExpressionDescription()
            linkThoughtIDExpr.name = "thoughtID"
            linkThoughtIDExpr.expression = NSExpression(forKeyPath: "thought.id")
            linkThoughtIDExpr.expressionResultType = .UUIDAttributeType

            let linkTopicIDExpr = NSExpressionDescription()
            linkTopicIDExpr.name = "topicID"
            linkTopicIDExpr.expression = NSExpression(forKeyPath: "topic.id")
            linkTopicIDExpr.expressionResultType = .UUIDAttributeType

            let linkReq = NSFetchRequest<NSDictionary>(entityName: "ThoughtTopicLink")
            linkReq.resultType = .dictionaryResultType
            if isScopedBatch {
                linkReq.predicate = NSPredicate(
                    format: "thought.deletedAt == nil AND topic.deletedAt == nil AND thought.id IN %@",
                    batchIDs
                )
            } else {
                linkReq.predicate = NSPredicate(format: "thought.deletedAt == nil AND topic.deletedAt == nil")
            }
            linkReq.propertiesToFetch = [linkThoughtIDExpr, linkTopicIDExpr, "source", "state"]

            let linkRows = try context.fetch(linkReq)
            for row in linkRows {
                guard let tid = row["thoughtID"] as? UUID,
                      let topicID = row["topicID"] as? UUID,
                      let stateRaw = row["state"] as? String else { continue }
                let sourceRaw = (row["source"] as? String) ?? ""
                let rank: Int
                let isActive: Bool
                if (sourceRaw == "user/manual" || sourceRaw == "user/acceptedSuggestion") && stateRaw == "active" {
                    rank = 0; isActive = true
                } else if stateRaw == "rejected" {
                    rank = 1; isActive = false
                } else if sourceRaw == "ai/v3" && stateRaw == "active" {
                    rank = 2; isActive = true
                } else if stateRaw == "active" {
                    rank = 3; isActive = true
                } else {
                    rank = 4; isActive = false
                }
                if let existing = linkDecisionByThought[tid]?[topicID] {
                    if rank < existing.rank {
                        linkDecisionByThought[tid, default: [:]][topicID] = (rank, isActive)
                    }
                } else {
                    linkDecisionByThought[tid, default: [:]][topicID] = (rank, isActive)
                }
            }
        }

        // 5. 组装轻量 ThoughtSearchRecord 数组
        var result: [ThoughtSearchRecord] = []
        result.reserveCapacity(orderedIDs.count)

        for id in orderedIDs {
            guard let raw = survivorByID[id] else { continue }
            let manuals = manualTagsByThought[id] ?? []
            let ais = visibleAITagsByThought[id] ?? []
            var searchable: [String] = []
            searchable.reserveCapacity(manuals.count + ais.count)
            var seenNames = Set<String>()
            for n in manuals where seenNames.insert(n).inserted { searchable.append(n) }
            for n in ais where seenNames.insert(n).inserted { searchable.append(n) }

            var effectiveTopics: Set<UUID> = []
            if let decisions = linkDecisionByThought[id], !decisions.isEmpty {
                for (topicID, decision) in decisions where decision.isActive {
                    effectiveTopics.insert(topicID)
                }
                if let legacy = legacyTopicsByThought[id] {
                    for topicID in legacy where decisions[topicID] == nil {
                        effectiveTopics.insert(topicID)
                    }
                }
            } else if let legacy = legacyTopicsByThought[id] {
                effectiveTopics = legacy
            }

            let hasActive = effectiveTopics.contains { topicID in
                let st = activeTopicStatusByID[topicID] ?? ""
                return st != "hidden" && st != "merged"
            }

            let contentPrepared = prepareSearchText(raw.content)
            var tagFastFlags: [Bool] = []
            var fastTagsLowercased: [String] = []
            tagFastFlags.reserveCapacity(searchable.count)
            fastTagsLowercased.reserveCapacity(searchable.count)
            for tagText in searchable {
                let prepared = prepareSearchText(tagText)
                tagFastFlags.append(prepared.isFast)
                fastTagsLowercased.append(prepared.fastLowercased)
            }

            result.append(ThoughtSearchRecord(
                id: raw.id,
                createdAt: raw.createdAt,
                updatedAt: raw.updatedAt,
                isArchived: raw.isArchived,
                mood: raw.mood,
                organizedStatus: raw.organizedStatus,
                topicConfidence: raw.topicConfidence,
                content: raw.content,
                manualTagNames: manuals,
                visibleAITagNames: ais,
                searchableTagNames: searchable,
                isFastContent: contentPrepared.isFast,
                fastContentLowercased: contentPrepared.fastLowercased,
                tagFastFlags: tagFastFlags,
                fastTagsLowercased: fastTagsLowercased,
                physicalRowNumber: raw.pk,
                userTagPathKeys: Array(userTagKeysByThought[id] ?? []),
                effectiveTopicIDs: effectiveTopics,
                hasClassificationTopic: classificationTopicsByThought[id] ?? false,
                hasActiveTopic: hasActive
            ))
        }

        return BatchBuildResult(records: result, rawRowCount: rawRowCount)
    }

    // MARK: - 统一检索评估（内存快照与降级分批共享 100% 同一套逻辑）

    private static nonisolated func evaluateSearch(
        records: [ThoughtSearchRecord],
        request: ThoughtSearchRequest,
        startTime: TimeInterval
    ) -> ThoughtSearchResult {
        let endOfDayDate: Date?
        if let end = request.filters?.endDate {
            endOfDayDate = Calendar.current.date(bySettingHour: 23, minute: 59, second: 59, of: end) ?? end
        } else {
            endOfDayDate = nil
        }

        let trimmedQuery = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawQuery = request.query

        var scoped: [ThoughtSearchRecord] = []
        scoped.reserveCapacity(min(records.count, 512))

        for (idx, rec) in records.enumerated() {
            if idx & 0x3FF == 0, Task.isCancelled {
                return emptyResult(queryVersion: request.queryVersion)
            }
            guard matchesScope(rec, scope: request.scope) else { continue }
            if let tagName = request.selectedTagName,
               !ThoughtTagPresentation.matches(tagName, manualNames: rec.manualTagNames, aiNames: rec.visibleAITagNames) {
                continue
            }
            if let filters = request.filters, !filters.isEmpty {
                if !matchesFilters(rec, filters: filters, endOfDay: endOfDayDate, request: request) {
                    continue
                }
            }
            scoped.append(rec)
        }

        sortRecords(&scoped, order: request.sortOrder, isArchivedScope: request.scope == .archived)

        if Task.isCancelled {
            return emptyResult(queryVersion: request.queryVersion)
        }

        let matchedRecords: [ThoughtSearchRecord]
        let keywordCount: Int

        if rawQuery.isEmpty {
            matchedRecords = scoped
            keywordCount = scoped.count
        } else {
            let preparedQuery = prepareSearchText(rawQuery)
            var keywordHits: [ThoughtSearchRecord] = []
            var keywordIDSet = Set<UUID>()
            for (idx, rec) in scoped.enumerated() {
                if idx & 0x3FF == 0, Task.isCancelled {
                    return emptyResult(queryVersion: request.queryVersion)
                }
                if matchesKeyword(rec, rawQuery: rawQuery, preparedQuery: preparedQuery) {
                    keywordHits.append(rec)
                    keywordIDSet.insert(rec.id)
                }
            }
            keywordCount = keywordHits.count

            if request.semanticHits.isEmpty {
                matchedRecords = keywordHits
            } else {
                var semanticOnly: [ThoughtSearchRecord] = []
                for rec in scoped {
                    if request.semanticHits[rec.id] != nil, !keywordIDSet.contains(rec.id) {
                        semanticOnly.append(rec)
                    }
                }
                matchedRecords = keywordHits + semanticOnly
            }
        }

        var earliest: Date?
        var latest: Date?
        for rec in matchedRecords {
            if let e = earliest {
                if rec.createdAt < e { earliest = rec.createdAt }
            } else {
                earliest = rec.createdAt
            }
            if let l = latest {
                if rec.createdAt > l { latest = rec.createdAt }
            } else {
                latest = rec.createdAt
            }
        }

        var archivedCount = 0
        if request.scope != .archived, matchedRecords.isEmpty, trimmedQuery.count >= 2 {
            let preparedTrimmed = prepareSearchText(trimmedQuery)
            for rec in records where rec.isArchived {
                if matchesKeyword(rec, rawQuery: trimmedQuery, preparedQuery: preparedTrimmed) {
                    archivedCount += 1
                }
            }
        }

        let elapsedMs = (ProcessInfo.processInfo.systemUptime - startTime) * 1000.0
        return ThoughtSearchResult(
            queryVersion: request.queryVersion,
            matchedIDs: matchedRecords.map(\.id),
            keywordMatchCount: keywordCount,
            archivedMatchCount: archivedCount,
            totalCount: matchedRecords.count,
            earliestCreatedAt: earliest,
            latestCreatedAt: latest,
            elapsedMs: elapsedMs
        )
    }

    // MARK: - 匹配与排序纯逻辑

    private static nonisolated func emptyResult(queryVersion: UInt64) -> ThoughtSearchResult {
        ThoughtSearchResult(
            queryVersion: queryVersion,
            matchedIDs: [],
            keywordMatchCount: 0,
            archivedMatchCount: 0,
            totalCount: 0,
            earliestCreatedAt: nil,
            latestCreatedAt: nil,
            elapsedMs: 0
        )
    }

    /// 解析 Core Data SQLite objectID 的真实物理行号（URI 末段格式为 "p12345"）
    static nonisolated func physicalRowNumber(_ objectID: NSManagedObjectID) -> Int {
        ThoughtRepository.physicalRowNumber(objectID)
    }

    private static nonisolated func matchesScope(_ rec: ThoughtSearchRecord, scope: ThoughtSearchScope) -> Bool {
        switch scope {
        case .all:
            return !rec.isArchived
        case .archived:
            return rec.isArchived
        case .unclassified:
            return !rec.isArchived && !rec.hasClassificationTopic
        case .topic(let topicID):
            return !rec.isArchived && rec.effectiveTopicIDs.contains(topicID)
        case .userTag(let pathKey):
            guard !rec.isArchived else { return false }
            return rec.userTagPathKeys.contains { ThoughtTagNormalizer.matchesFullPath(tagKey: $0, scopePathKey: pathKey) }
        case .aiTag(let tagName):
            guard !rec.isArchived else { return false }
            return ThoughtTagPresentation.matches(tagName, manualNames: rec.manualTagNames, aiNames: rec.visibleAITagNames)
        }
    }

    private static nonisolated func matchesFilters(
        _ rec: ThoughtSearchRecord,
        filters: ThoughtSearchFilterSpec,
        endOfDay: Date?,
        request: ThoughtSearchRequest
    ) -> Bool {
        if let mood = filters.mood, rec.mood != mood {
            return false
        }
        if let start = filters.startDate, rec.createdAt < start {
            return false
        }
        if let end = endOfDay, rec.createdAt > end {
            return false
        }
        if let stateRaw = filters.organizationStateRaw {
            switch stateRaw {
            case "整理失败":
                if rec.organizedStatus != "failed" { return false }
            case "未归类":
                if !(rec.organizedStatus == "organized" && !rec.hasActiveTopic) { return false }
            case "待确认":
                guard rec.organizedStatus == "organized" else { return false }
                let lowConfidenceTopic = rec.topicConfidence > 0
                    && rec.topicConfidence < request.topicConfirmationThreshold
                if lowConfidenceTopic { return true }
                let hasNewTag = !rec.visibleAITagNames.isEmpty
                    && ThoughtOrganizationPresentationPolicy.aiTagPresentation(
                        hasAITagAssignments: true,
                        aiTagNames: rec.visibleAITagNames,
                        recognizedTagKeys: request.recognizedTagKeys
                    ) == .pendingConfirmation
                if !hasNewTag { return false }
            default:
                break
            }
        }
        return true
    }

    /// 预分析文本是否 100% 安全走纯 ASCII/CJK 字面快路径：
    /// 仅当文本所有标量均落在 ASCII 可打印/空白字符（0x09, 0x0A, 0x0D, 0x20...0x7E）、
    /// 常用 CJK 统一表意文字（0x4E00...0x9FFF）或中文基础标点（0x3000...0x303F）时，
    /// 才确认不存在任何 Unicode 规范化分解、组合字符或跨字符大小写映射（如 ẞ→ss、K→k、ắ→Ắ、가→가），
    /// 可安全仅做 ASCII A-Z 转小写后走 .literal 匹配；
    /// 其余任意文本或查询词均自动回退系统原生 localizedCaseInsensitiveContains，保证与旧实现 100% 语义等价。
    nonisolated struct PreparedSearchText: Sendable {
        let isFast: Bool
        let fastLowercased: String
    }

    static nonisolated func prepareSearchText(_ text: String) -> PreparedSearchText {
        var hasUppercaseASCII = false
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v >= 0x41 && v <= 0x5A {
                hasUppercaseASCII = true
            } else if (v >= 0x20 && v <= 0x7E)
                || v == 0x0A || v == 0x0D || v == 0x09
                || (v >= 0x4E00 && v <= 0x9FFF)
                || (v >= 0x3000 && v <= 0x303F) {
                continue
            } else {
                return PreparedSearchText(isFast: false, fastLowercased: "")
            }
        }
        if !hasUppercaseASCII {
            return PreparedSearchText(isFast: true, fastLowercased: text)
        }
        // 纯 ASCII 大写转小写（零 Foundation locale 分配）
        var bytes = Array(text.utf8)
        for i in bytes.indices {
            if bytes[i] >= 0x41 && bytes[i] <= 0x5A {
                bytes[i] &+= 32
            }
        }
        return PreparedSearchText(isFast: true, fastLowercased: String(decoding: bytes, as: UTF8.self))
    }

    private static nonisolated func matchesKeyword(
        _ rec: ThoughtSearchRecord,
        rawQuery: String,
        preparedQuery: PreparedSearchText
    ) -> Bool {
        guard !rawQuery.isEmpty else { return true }
        // 1. 正文匹配：双轨（双方均确认安全才走 .literal 快路径，否则原生 localizedCaseInsensitiveContains）
        if rec.isFastContent && preparedQuery.isFast {
            if !rec.fastContentLowercased.utf8.isEmpty,
               rec.fastContentLowercased.range(of: preparedQuery.fastLowercased, options: .literal) != nil {
                return true
            }
        } else if rec.content.localizedCaseInsensitiveContains(rawQuery) {
            return true
        }
        // 2. 标签匹配：同样双轨
        for idx in rec.searchableTagNames.indices {
            if idx < rec.tagFastFlags.count && rec.tagFastFlags[idx] && preparedQuery.isFast {
                if rec.fastTagsLowercased[idx].range(of: preparedQuery.fastLowercased, options: .literal) != nil {
                    return true
                }
            } else if rec.searchableTagNames[idx].localizedCaseInsensitiveContains(rawQuery) {
                return true
            }
        }
        return false
    }

    private static nonisolated func sortRecords(
        _ list: inout [ThoughtSearchRecord],
        order: ThoughtSearchSortOrder,
        isArchivedScope: Bool
    ) {
        if isArchivedScope && order == .createdAtDescending {
            list.sort {
                if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                return $0.id.uuidString < $1.id.uuidString
            }
            return
        }
        switch order {
        case .createdAtDescending:
            list.sort {
                if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                return $0.id.uuidString < $1.id.uuidString
            }
        case .createdAtAscending:
            list.sort {
                if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                return $0.id.uuidString < $1.id.uuidString
            }
        case .updatedAtDescending:
            list.sort {
                if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                return $0.id.uuidString < $1.id.uuidString
            }
        case .mood:
            list.sort {
                let lhs = $0.mood ?? ""
                let rhs = $1.mood ?? ""
                if lhs != rhs { return lhs < rhs }
                return $0.id.uuidString < $1.id.uuidString
            }
        }
    }

    // MARK: - 超大容量 / 异常降级路径（完整语义分批流式扫描）

    /// 不常驻全量内存快照时，按 500 条分批流式读取并实时执行与内存快照 100% 相同的
    /// 范围过滤、标签/主题匹配、面板筛选、关键词/语义融合、稳定排序、归档计数与聚合统计。
    private func fallbackBatchedSearch(_ request: ThoughtSearchRequest, startTime: TimeInterval) async -> ThoughtSearchResult {
        let container = containerProvider()
        let bgContext = container.newBackgroundContext()
        bgContext.undoManager = nil

        let endOfDayDate: Date?
        if let end = request.filters?.endDate {
            endOfDayDate = Calendar.current.date(bySettingHour: 23, minute: 59, second: 59, of: end) ?? end
        } else {
            endOfDayDate = nil
        }

        let rawQuery = request.query
        let trimmedQuery = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let preparedRawQuery = rawQuery.isEmpty ? PreparedSearchText(isFast: true, fastLowercased: "") : Self.prepareSearchText(rawQuery)
        let preparedTrimmedQuery = trimmedQuery.count >= 2 ? Self.prepareSearchText(trimmedQuery) : PreparedSearchText(isFast: true, fastLowercased: "")

        // 跨批去重容器：同 ID 保留最小物理行号（physicalRowNumber），保证副本胜出规则与常驻索引 100% 一致
        var survivorKeywordByID: [UUID: ThoughtSearchRecord] = [:]
        var survivorSemanticByID: [UUID: ThoughtSearchRecord] = [:]
        var survivorArchivedMatchIDs = Set<UUID>()
        var bestPKByID: [UUID: Int] = [:]

        let batchSize = 500
        var rawOffset = 0
        let basePredicate = NSPredicate(format: "deletedAt == nil")

        while !Task.isCancelled {
            let currentOffset = rawOffset
            let batch: BatchBuildResult
            do {
                batch = try await bgContext.perform {
                    try Self.buildRecordsForBatch(in: bgContext, predicate: basePredicate, offset: currentOffset, limit: batchSize)
                }
            } catch {
                logger.error("降级分批搜索失败：\(error.localizedDescription)")
                return Self.emptyResult(queryVersion: request.queryVersion)
            }
            if batch.rawRowCount == 0 { break }

            for rec in batch.records {
                // 跨批副本裁决：若已见过同 ID 且之前记录的物理行号更小，则跳过当前较晚副本
                if let existingPK = bestPKByID[rec.id], existingPK <= rec.physicalRowNumber {
                    continue
                }
                bestPKByID[rec.id] = rec.physicalRowNumber
                // 若当前记录物理行号更小，先清除旧副本可能进入的候选槽位再重新评估
                survivorKeywordByID.removeValue(forKey: rec.id)
                survivorSemanticByID.removeValue(forKey: rec.id)
                survivorArchivedMatchIDs.remove(rec.id)

                // 已归档计数候选（非已归档范围时流式统计）
                if request.scope != .archived, rec.isArchived, trimmedQuery.count >= 2 {
                    if Self.matchesKeyword(rec, rawQuery: trimmedQuery, preparedQuery: preparedTrimmedQuery) {
                        survivorArchivedMatchIDs.insert(rec.id)
                    }
                }

                guard Self.matchesScope(rec, scope: request.scope) else { continue }
                if let tagName = request.selectedTagName,
                   !ThoughtTagPresentation.matches(tagName, manualNames: rec.manualTagNames, aiNames: rec.visibleAITagNames) {
                    continue
                }
                if let filters = request.filters, !filters.isEmpty {
                    if !Self.matchesFilters(rec, filters: filters, endOfDay: endOfDayDate, request: request) {
                        continue
                    }
                }

                if rawQuery.isEmpty {
                    survivorKeywordByID[rec.id] = rec
                } else if Self.matchesKeyword(rec, rawQuery: rawQuery, preparedQuery: preparedRawQuery) {
                    survivorKeywordByID[rec.id] = rec
                } else if request.semanticHits[rec.id] != nil {
                    survivorSemanticByID[rec.id] = rec
                }
            }

            // 严格按数据库原始读取行数推进游标并判断是否到达末尾（绝不用去重后的 batch.records.count）
            rawOffset += batch.rawRowCount
            if batch.rawRowCount < batchSize { break }
        }

        if Task.isCancelled {
            return Self.emptyResult(queryVersion: request.queryVersion)
        }

        var keywordHits = Array(survivorKeywordByID.values)
        var semanticOnly = survivorSemanticByID.values.filter { survivorKeywordByID[$0.id] == nil }
        Self.sortRecords(&keywordHits, order: request.sortOrder, isArchivedScope: request.scope == .archived)
        Self.sortRecords(&semanticOnly, order: request.sortOrder, isArchivedScope: request.scope == .archived)
        let merged = keywordHits + semanticOnly

        var earliest: Date?
        var latest: Date?
        for rec in merged {
            if let e = earliest {
                if rec.createdAt < e { earliest = rec.createdAt }
            } else {
                earliest = rec.createdAt
            }
            if let l = latest {
                if rec.createdAt > l { latest = rec.createdAt }
            } else {
                latest = rec.createdAt
            }
        }

        let effectiveArchivedCount = merged.isEmpty ? survivorArchivedMatchIDs.count : 0
        let elapsedMs = (ProcessInfo.processInfo.systemUptime - startTime) * 1000.0
        return ThoughtSearchResult(
            queryVersion: request.queryVersion,
            matchedIDs: merged.map(\.id),
            keywordMatchCount: keywordHits.count,
            archivedMatchCount: effectiveArchivedCount,
            totalCount: merged.count,
            earliestCreatedAt: earliest,
            latestCreatedAt: latest,
            elapsedMs: elapsedMs
        )
    }
}

// MARK: - 搜索会话版本与取消控制器（供 View 与并发竞态单元测试共用）

/// 管理搜索查询版本号、任务取消与晚到结果防覆盖的状态机。
/// 每次新输入、清空、返回或数据变更均递增 `currentVersion` 并取消在途任务，
/// 任何版本号落后的晚到结果一律丢弃，绝不污染当前展示结果。
@MainActor
final class ThoughtSearchSessionController {
    private(set) var currentVersion: UInt64 = 0
    private(set) var isSearching: Bool = false
    private(set) var latestAppliedResult: ThoughtSearchResult?
    private var activeTask: Task<Void, Never>?

    /// 发起一次新搜索，自动取消上一条在途任务并分配新版本号。
    @discardableResult
    func submit(
        debounceNs: UInt64 = 0,
        execute: @escaping @Sendable (UInt64) async -> ThoughtSearchResult,
        onApply: @escaping @MainActor (ThoughtSearchResult) -> Void
    ) -> UInt64 {
        activeTask?.cancel()
        currentVersion &+= 1
        let version = currentVersion
        isSearching = true

        activeTask = Task { [weak self] in
            if debounceNs > 0 {
                try? await Task.sleep(nanoseconds: debounceNs)
            }
            guard !Task.isCancelled else { return }
            let result = await execute(version)
            guard !Task.isCancelled else { return }
            guard let self, self.currentVersion == version, result.queryVersion == version else { return }
            self.isSearching = false
            self.latestAppliedResult = result
            onApply(result)
        }
        return version
    }

    /// 清空搜索、离开页面、或数据编辑/删除时调用：立即取消在途任务并推进版本号，使任何晚到结果作废。
    func cancelAndInvalidate(clearApplied: Bool = false) {
        activeTask?.cancel()
        activeTask = nil
        currentVersion &+= 1
        isSearching = false
        if clearApplied {
            latestAppliedResult = nil
        }
    }
}
