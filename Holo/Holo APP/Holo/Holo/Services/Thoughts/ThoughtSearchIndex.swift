//
//  ThoughtSearchIndex.swift
//  Holo
//
//  想法模块万级数据后台轻量搜索投影与版本化检索引擎（iOS / iPad / Mac 共享）
//
//  设计目标：
//  1. 彻底消除主线程全量扫描 30,000+ 条 Core Data 托管对象导致的输入卡顿与列表留白；
//  2. 在独立后台 NSManagedObjectContext 上通过标量字典投影构建纯值类型快照，绝不跨线程传托管对象；
//  3. 100% 严格等价旧实现的搜索与筛选语义：
//     - 关键词匹配：正文 + 手动/内联标签 + 已确认 AI 标签 + 有效 V2 AI 标签（basisTextHash 惰性校验）
//     - 被拒绝标签（rejectedAt != nil / rejectedAI）与过期 V2 AI 标签绝不错误命中
//     - 归档/删除/恢复、侧栏范围（全部/未归类/主题/#标签/AI标签/已归档）、日期与整理状态筛选全部支持
//     - 关键词命中优先 + 语义召回补充去重（且受当前范围与筛选约束）
//     - 已归档关键词命中计数在同一次后台查询内顺手完成，不再阻塞主线程
//  4. 明确的生命周期、容量上限与失效机制：
//     - 数据变更/云同步自动标脏延迟重建；
//     - 收到内存警告或显式 evict 时释放内存快照；
//     - 超过硬容量上限（150,000 条）时自动降级后台分页扫描，防止极端内存膨胀。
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

/// 后台搜索结果（仅传递稳定 UUID，绝不传 NSManagedObject）
nonisolated struct ThoughtSearchResult: Equatable, Sendable {
    let queryVersion: UInt64
    let matchedIDs: [UUID]
    let keywordMatchCount: Int
    let archivedMatchCount: Int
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
    /// 预折叠正文（构建快照时一次性完成大小写/变音折叠，避免搜索热路径对 30,000+ 条反复做 Unicode locale folding）
    let foldedContent: String
    /// 预折叠标签名（与 foldedContent 同口径）
    let foldedSearchableTags: [String]
    /// 侧栏 #标签 全路径 key 集合（manual/inline/confirmedAI + 兼容 tags）
    let userTagPathKeys: [String]
    /// 有效主题 ID 集合（ThoughtTopicLink 投影优先，兼容旧 Thought.topics）
    let effectiveTopicIDs: Set<UUID>
    /// 是否属于任一有效分类主题（未归类筛选口径）
    let hasClassificationTopic: Bool
    /// 是否属于任一非 hidden/merged 的有效主题（hasActiveTopic 口径）
    let hasActiveTopic: Bool
}

// MARK: - 后台轻量搜索索引 Actor

actor ThoughtSearchIndex {

    static let shared = ThoughtSearchIndex()

    /// 硬容量保护：超过此规模不常驻全量内存快照，改为后台分批扫描
    static let maxIndexedRecords = 150_000

    private let logger = Logger(subsystem: "com.holo.app", category: "ThoughtSearchIndex")
    private let containerProvider: @Sendable () -> NSPersistentContainer
    private var records: [ThoughtSearchRecord] = []
    private var isLoaded = false
    private var builtGeneration: UInt64 = 0
    private var lastBuildMs: Double = 0
    private var observersInstalled = false

    /// 同步脏版本号：通知到达或写入完成时在任意线程同步递增，
    /// 彻底消除「写入后紧跟搜索时异步 markDirty 尚未执行」的竞态。
    private let generationLock = NSLock()
    private nonisolated(unsafe) var dirtyGeneration: UInt64 = 1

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

    init(container: NSPersistentContainer? = nil) {
        if let container {
            self.containerProvider = { container }
        } else {
            self.containerProvider = { CoreDataStack.shared.persistentContainer }
        }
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
        records.removeAll(keepingCapacity: false)
        isLoaded = false
        invalidateSync()
    }

    /// 当前快照记录数（测试与诊断用）
    func cachedRecordCount() -> Int {
        records.count
    }

    /// 最近一次快照构建耗时（毫秒）
    func lastBuildDurationMs() -> Double {
        lastBuildMs
    }

    /// 静默预热快照（进入想法页后后台调用，不阻塞首屏）
    func warmUpIfNeeded() async {
        installObserversIfNeeded()
        await ensureFreshSnapshot()
    }

    /// 执行一次版本化后台搜索
    func search(_ request: ThoughtSearchRequest) async -> ThoughtSearchResult {
        let t0 = ProcessInfo.processInfo.systemUptime
        if Task.isCancelled {
            return ThoughtSearchResult(queryVersion: request.queryVersion, matchedIDs: [], keywordMatchCount: 0, archivedMatchCount: 0, elapsedMs: 0)
        }

        await ensureFreshSnapshot()

        if Task.isCancelled {
            return ThoughtSearchResult(queryVersion: request.queryVersion, matchedIDs: [], keywordMatchCount: 0, archivedMatchCount: 0, elapsedMs: 0)
        }

        // 若超过硬容量上限未常驻内存，走后台分批降级查询
        if !isLoaded {
            return await fallbackBatchedSearch(request, startTime: t0)
        }

        let endOfDayDate: Date?
        if let end = request.filters?.endDate {
            endOfDayDate = Calendar.current.date(bySettingHour: 23, minute: 59, second: 59, of: end) ?? end
        } else {
            endOfDayDate = nil
        }

        let trimmedQuery = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawQuery = request.query

        // 1. 按范围与筛选过滤（单次遍历，支持取消检查）
        var scoped: [ThoughtSearchRecord] = []
        scoped.reserveCapacity(min(records.count, 512))

        for (idx, rec) in records.enumerated() {
            if idx & 0x3FF == 0, Task.isCancelled {
                return ThoughtSearchResult(queryVersion: request.queryVersion, matchedIDs: [], keywordMatchCount: 0, archivedMatchCount: 0, elapsedMs: 0)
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

        // 2. 排序（与默认/指定排序一致）
        sortRecords(&scoped, order: request.sortOrder, isArchivedScope: request.scope == .archived)

        if Task.isCancelled {
            return ThoughtSearchResult(queryVersion: request.queryVersion, matchedIDs: [], keywordMatchCount: 0, archivedMatchCount: 0, elapsedMs: 0)
        }

        // 3. 关键词 + 语义融合（与旧 ThoughtListView.filteredThoughts 100% 等价）
        let finalIDs: [UUID]
        let keywordCount: Int

        if rawQuery.isEmpty {
            finalIDs = scoped.map(\.id)
            keywordCount = finalIDs.count
        } else {
            let foldedRawQuery = Self.foldForSearch(rawQuery)
            var keywordIDs: [UUID] = []
            var keywordIDSet = Set<UUID>()
            for (idx, rec) in scoped.enumerated() {
                if idx & 0x3FF == 0, Task.isCancelled {
                    return ThoughtSearchResult(queryVersion: request.queryVersion, matchedIDs: [], keywordMatchCount: 0, archivedMatchCount: 0, elapsedMs: 0)
                }
                if matchesKeyword(rec, foldedQuery: foldedRawQuery) {
                    keywordIDs.append(rec.id)
                    keywordIDSet.insert(rec.id)
                }
            }
            keywordCount = keywordIDs.count

            if request.semanticHits.isEmpty {
                finalIDs = keywordIDs
            } else {
                var semanticOnly: [UUID] = []
                for rec in scoped {
                    if request.semanticHits[rec.id] != nil, !keywordIDSet.contains(rec.id) {
                        semanticOnly.append(rec.id)
                    }
                }
                finalIDs = keywordIDs + semanticOnly
            }
        }

        // 4. 已归档命中计数（非已归档范围、关键词 ≥ 2 字且当前范围无命中时顺手算出）
        var archivedCount = 0
        if request.scope != .archived, finalIDs.isEmpty, trimmedQuery.count >= 2 {
            let foldedTrimmed = Self.foldForSearch(trimmedQuery)
            for rec in records where rec.isArchived {
                if matchesKeyword(rec, foldedQuery: foldedTrimmed) {
                    archivedCount += 1
                }
            }
        }

        let elapsedMs = (ProcessInfo.processInfo.systemUptime - t0) * 1000.0
        return ThoughtSearchResult(
            queryVersion: request.queryVersion,
            matchedIDs: finalIDs,
            keywordMatchCount: keywordCount,
            archivedMatchCount: archivedCount,
            elapsedMs: elapsedMs
        )
    }

    // MARK: - 快照构建（独立后台上下文 + 标量字典投影）

    private func ensureFreshSnapshot() async {
        let targetGen = currentDirtyGeneration()
        guard !isLoaded || builtGeneration != targetGen else { return }
        let t0 = ProcessInfo.processInfo.systemUptime
        let container = containerProvider()
        let bgContext = container.newBackgroundContext()
        bgContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        bgContext.undoManager = nil

        let built: [ThoughtSearchRecord]? = await bgContext.perform {
            Self.buildSnapshotSync(in: bgContext)
        }

        if let built {
            records = built
            isLoaded = true
            builtGeneration = targetGen
            lastBuildMs = (ProcessInfo.processInfo.systemUptime - t0) * 1000.0
            logger.debug("ThoughtSearchIndex 快照构建完成：\(built.count) 条，耗时 \(String(format: "%.1f", self.lastBuildMs))ms")
        } else {
            records.removeAll(keepingCapacity: false)
            isLoaded = false
            builtGeneration = targetGen
        }
    }

    /// 在后台上下文中一次性以标量字典投影构建全部未软删想法的轻量搜索快照。
    /// 不读取 imageData / richContentJSON 等大二进制或大 JSON 列，不触发 N+1 fault。
    private static nonisolated func buildSnapshotSync(in context: NSManagedObjectContext) -> [ThoughtSearchRecord]? {
        // 0. 容量检查
        let countReq = NSFetchRequest<NSNumber>(entityName: "Thought")
        countReq.predicate = NSPredicate(format: "deletedAt == nil")
        let totalCount = (try? context.count(for: countReq)) ?? 0
        if totalCount > maxIndexedRecords {
            return nil
        }
        if totalCount == 0 {
            return []
        }

        // 1. 标量字典投影读取全部未软删 Thought（保留 objectID 用于同步副本最小物理行号裁决）
        let thoughtOIDExpr = NSExpressionDescription()
        thoughtOIDExpr.name = "oid"
        thoughtOIDExpr.expression = NSExpression.expressionForEvaluatedObject()
        thoughtOIDExpr.expressionResultType = .objectIDAttributeType

        let thoughtReq = NSFetchRequest<NSDictionary>(entityName: "Thought")
        thoughtReq.resultType = .dictionaryResultType
        thoughtReq.predicate = NSPredicate(format: "deletedAt == nil")
        thoughtReq.propertiesToFetch = [
            thoughtOIDExpr,
            "id", "content", "createdAt", "updatedAt",
            "isArchived", "mood", "organizedStatus", "topicConfidence"
        ]
        thoughtReq.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: false)]

        guard let rawThoughts = try? context.fetch(thoughtReq) else { return [] }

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

        // 同步副本去重：同 id 仅保留最小物理行号（与 ThoughtRepository.deduplicatingCopies 严格一致）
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

        // 2. 标量字典投影读取有效 ThoughtTagAssignment（rejectedAt == nil 且 thought.deletedAt == nil）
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
        assignReq.predicate = NSPredicate(format: "rejectedAt == nil AND thought.deletedAt == nil AND tag.deletedAt == nil")
        assignReq.propertiesToFetch = [
            assignThoughtIDExpr, assignTagNameExpr,
            "source", "indexVersion", "indexState", "basisTextHash"
        ]

        var manualTagsByThought: [UUID: [String]] = [:]
        var visibleAITagsByThought: [UUID: [String]] = [:]
        var userTagKeysByThought: [UUID: Set<String>] = [:]
        // 惰性缓存每条想法的正文 hash：仅当遇到 V2 active AI assignment 时才计算
        var contentHashCacheByThought: [UUID: String] = [:]

        if let assignRows = try? context.fetch(assignReq) {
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
        }

        // 3. 兼容仅写入旧关系 Thought.tags（无 assignment）的极少数遗留/测试记录：
        // 只查 tags.@count > 0 且 tagAssignments.@count == 0 的记录，避免在 30,000 条正常双写库上 fault 全量托管对象。
        let legacyTagThoughtReq = Thought.fetchRequest()
        legacyTagThoughtReq.predicate = NSPredicate(format: "deletedAt == nil AND tags.@count > 0 AND tagAssignments.@count == 0")
        legacyTagThoughtReq.relationshipKeyPathsForPrefetching = ["tags"]
        legacyTagThoughtReq.fetchBatchSize = 200
        if let legacyThoughts = try? context.fetch(legacyTagThoughtReq), !legacyThoughts.isEmpty {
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
        }

        // 4. 主题关系投影（Topic 表体量极小，一次性读取 Topic + ThoughtTopicLink）
        let topicReq = Topic.fetchRequest()
        topicReq.predicate = NSPredicate(format: "deletedAt == nil")
        var activeTopicStatusByID: [UUID: String] = [:]
        var legacyTopicsByThought: [UUID: Set<UUID>] = [:]
        var classificationTopicsByThought: [UUID: Bool] = [:]
        if let topics = try? context.fetch(topicReq) {
            for topic in topics {
                activeTopicStatusByID[topic.id] = topic.status
                let isClassification = (topic.status == Topic.TopicStatus.classification.rawValue)
                if let linked = topic.thoughts as? Set<Thought> {
                    for t in linked where t.deletedAt == nil {
                        legacyTopicsByThought[t.id, default: []].insert(topic.id)
                        if isClassification {
                            classificationTopicsByThought[t.id] = true
                        }
                    }
                }
            }
        }

        // 读取 ThoughtTopicLink 裁决（user active > rejected > ai/v3 > legacy）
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
        linkReq.predicate = NSPredicate(format: "thought.deletedAt == nil AND topic.deletedAt == nil")
        linkReq.propertiesToFetch = [linkThoughtIDExpr, linkTopicIDExpr, "source", "state"]

        // pair -> best (rank, isActive)
        var linkDecisionByThought: [UUID: [UUID: (rank: Int, isActive: Bool)]] = [:]
        if let linkRows = try? context.fetch(linkReq) {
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

            // 合并有效主题（link 优先，无 link 时回退 legacy）
            var effectiveTopics: Set<UUID> = []
            if let decisions = linkDecisionByThought[id], !decisions.isEmpty {
                for (topicID, decision) in decisions where decision.isActive {
                    effectiveTopics.insert(topicID)
                }
                // 未被 link 覆盖（既无 active 也无 rejected）的 legacy 关系保留兼容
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
                foldedContent: Self.foldForSearch(raw.content),
                foldedSearchableTags: searchable.map { Self.foldForSearch($0) },
                userTagPathKeys: Array(userTagKeysByThought[id] ?? []),
                effectiveTopicIDs: effectiveTopics,
                hasClassificationTopic: classificationTopicsByThought[id] ?? false,
                hasActiveTopic: hasActive
            ))
        }

        return result
    }

    // MARK: - 匹配与排序纯逻辑

    private static nonisolated func physicalRowNumber(_ objectID: NSManagedObjectID) -> Int {
        Int(objectID.uriRepresentation().lastPathComponent) ?? Int.max
    }

    private func matchesScope(_ rec: ThoughtSearchRecord, scope: ThoughtSearchScope) -> Bool {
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

    private func matchesFilters(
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

    private static nonisolated func foldForSearch(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    private func matchesKeyword(_ rec: ThoughtSearchRecord, foldedQuery: String) -> Bool {
        if rec.foldedContent.utf8.isEmpty == false,
           rec.foldedContent.range(of: foldedQuery, options: .literal) != nil {
            return true
        }
        for tagName in rec.foldedSearchableTags {
            if tagName.range(of: foldedQuery, options: .literal) != nil {
                return true
            }
        }
        return false
    }

    private func sortRecords(
        _ list: inout [ThoughtSearchRecord],
        order: ThoughtSearchSortOrder,
        isArchivedScope: Bool
    ) {
        if isArchivedScope && order == .createdAtDescending {
            // 与 ThoughtRepository.fetchArchived 保持一致：已归档按 updatedAt 降序
            list.sort { $0.updatedAt > $1.updatedAt }
            return
        }
        switch order {
        case .createdAtDescending:
            list.sort { $0.createdAt > $1.createdAt }
        case .createdAtAscending:
            list.sort { $0.createdAt < $1.createdAt }
        case .updatedAtDescending:
            list.sort { $0.updatedAt > $1.updatedAt }
        case .mood:
            list.sort { ($0.mood ?? "") < ($1.mood ?? "") }
        }
    }

    // MARK: - 超大容量降级路径（>150,000 条）

    private func fallbackBatchedSearch(_ request: ThoughtSearchRequest, startTime: TimeInterval) async -> ThoughtSearchResult {
        let container = containerProvider()
        let bgContext = container.newBackgroundContext()
        let ids: [UUID] = await bgContext.perform {
            let fetch = Thought.fetchRequest()
            var predicates: [NSPredicate] = [NSPredicate(format: "deletedAt == nil")]
            predicates.append(NSPredicate(format: "isArchived == %@", NSNumber(value: request.scope == .archived)))
            if !request.query.isEmpty {
                let c = NSPredicate(format: "content CONTAINS[cd] %@", request.query)
                let t = NSPredicate(format: "ANY tags.name CONTAINS[cd] %@", request.query)
                predicates.append(NSCompoundPredicate(orPredicateWithSubpredicates: [c, t]))
            }
            fetch.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
            fetch.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: false)]
            fetch.fetchBatchSize = 200
            let rows = (try? bgContext.fetch(fetch)) ?? []
            return rows.map(\.id)
        }
        let elapsed = (ProcessInfo.processInfo.systemUptime - startTime) * 1000.0
        return ThoughtSearchResult(
            queryVersion: request.queryVersion,
            matchedIDs: ids,
            keywordMatchCount: ids.count,
            archivedMatchCount: 0,
            elapsedMs: elapsed
        )
    }
}
