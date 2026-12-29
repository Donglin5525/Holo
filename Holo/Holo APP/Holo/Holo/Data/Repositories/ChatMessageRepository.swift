//
//  ChatMessageRepository.swift
//  Holo
//
//  ChatMessage 数据仓库
//  管理 AI 对话消息的 CRUD 操作
//

import Foundation
import CoreData
import Combine
import os.log

@MainActor
final class ChatMessageRepository: ObservableObject {

    static let shared = ChatMessageRepository()

    @Published private(set) var messages: [ChatMessageViewData] = []
    @Published private(set) var hasEarlierSessions: Bool = false

    private let logger = Logger(subsystem: "com.holo.app", category: "ChatMessageRepository")
    private var liveMessageCache: [UUID: ChatMessage] = [:]
    private var oldestLoadedTimestamp: Date?
    private let sessionGap: TimeInterval = 4 * 60 * 60 // 4 小时会话边界

    /// 延迟初始化 context，避免 init 时触发 CoreDataStack 懒加载
    /// CoreDataStack 在 HoloApp.init() 中异步启动，store 后台加载
    /// HomeView.task 中 await waitUntilReady() 后再通过 lazy var 访问 context
    /// 使用 lazy 确保只在真正需要读/写消息时才触发
    private lazy var context: NSManagedObjectContext = CoreDataStack.shared.viewContext

    /// init 不做任何 I/O 操作，避免阻塞主线程
    private init() {
        registerCloudSyncRefreshIfNeeded()
    }

    // MARK: - iCloud 远程变更刷新

    /// 新设备上 CloudKit 后台导入晚于聊天页首载：不监听远程变更会一直停在空会话。
    /// 仅在当前没有任何消息时重拉当前会话，避免用户正在浏览时整体替换列表打断浏览；
    /// 已有本地消息的设备上，新消息本就由本地写入链路刷新，无需整体重载。
    private var cloudSyncObserver: NSObjectProtocol?
    /// 后台预热历史 AI 回复排版缓存的回调（由 Views/Chat 注入，保持非界面层单向依赖）
    var responsePrewarmer: (@Sendable ([String]) -> Void)?

    private func registerCloudSyncRefreshIfNeeded() {
        guard cloudSyncObserver == nil else { return }
        cloudSyncObserver = CloudImportRelay.shared.addObserver { [weak self] in
            Task { @MainActor in self?.reloadAfterCloudSyncIfEmpty() }
        }
    }

    private func reloadAfterCloudSyncIfEmpty() {
        guard messages.isEmpty else { return }
        Task { await loadCurrentSessionLightweightMessagesAsync() }
    }

    // MARK: - Load

    /// 同 id 消息字典行去重（CloudKit 副本行），保留首个。
    /// 字典结果类型拿不到 objectID/物理行号；fetch 均按时间倒序，首个即最新的一行。
    nonisolated private static func uniqueById(_ rows: [[String: Any]]) -> [[String: Any]] {
        var seen = Set<UUID>()
        return rows.filter { row in
            guard let id = row["id"] as? UUID else { return true }
            if seen.contains(id) { return false }
            seen.insert(id)
            return true
        }
    }

    /// 加载消息（按时间排序，限制最近 200 条）
    func loadMessages() {
        let request = ChatMessage.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil")
        request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]
        request.fetchLimit = 200

        do {
            let fetched = DuplicateRowFilter.deduplicatingCopies(try context.fetch(request))
            // CloudKit 同步理论上可产生同 id 双行；重复时保留后者（时间戳排序中更靠前=更新的）
            liveMessageCache = Dictionary(fetched.map { ($0.id, $0) }, uniquingKeysWith: { _, rhs in rhs })
            messages = fetched.reversed().map(ChatMessageViewData.init)
        } catch {
            logger.error("加载消息失败：\(error.localizedDescription)")
        }
    }

    /// 异步加载消息：
    /// 在后台上下文中直接转成值类型快照，避免界面持有 Core Data 对象。
    func loadMessagesAsync(limit: Int = 200) async {
        await CoreDataStack.shared.waitUntilReady()

        let snapshots: [ChatMessageViewData]

        do {
            snapshots = try await Task.detached(priority: .utility) {
                let context = CoreDataStack.shared.newBackgroundContext()
                return try await context.perform {
                    let request = NSFetchRequest<NSDictionary>(entityName: "ChatMessage")
                    request.resultType = .dictionaryResultType
                    request.propertiesToFetch = [
                        "id",
                        "role",
                        "content",
                        "timestamp",
                        "intent",
                        "extractedDataJSON",
                        "isStreaming",
                        "parentMessageId",
                        "parsedBatchJSON",
                        "executionBatchJSON",
                        "analysisContextJSON",
                        "agentResultJSON",
                        "insightResultJSON",
                        "messageType",
                        "rawLogJSON",
                        "contextPlanJSON",
                        "contextPlanRunJSON"
                    ]
                    request.predicate = NSPredicate(format: "deletedAt == nil")
                    request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]
                    request.fetchLimit = limit

                    return Self.uniqueById(
                        try context.fetch(request)
                            .reversed()
                            .compactMap { $0 as? [String: Any] }
                    )
                    .compactMap { ChatMessageViewData(dictionary: $0) }
                }
            }.value
        } catch {
            logger.error("后台加载消息快照失败：\(error.localizedDescription)")
            return
        }

        liveMessageCache.removeAll()
        messages = snapshots
        await prefillDeletionStates()
    }

    /// 轻量加载消息：只读取渲染文本气泡所需的字段，不读取重 JSON 元数据
    func loadLightweightMessagesAsync(limit: Int = 30) async {
        await CoreDataStack.shared.waitUntilReady()

        let snapshots: [ChatMessageViewData]

        do {
            snapshots = try await Task.detached(priority: .utility) {
                let context = CoreDataStack.shared.newBackgroundContext()
                return try await context.perform {
                    let request = NSFetchRequest<NSDictionary>(entityName: "ChatMessage")
                    request.resultType = .dictionaryResultType
                    request.propertiesToFetch = [
                        "id",
                        "role",
                        "content",
                        "timestamp",
                        "intent",
                        "extractedDataJSON",
                        "isStreaming",
                        "parentMessageId",
                        "analysisContextJSON",
                        "agentResultJSON",
                        "insightResultJSON",
                        "messageType",
                        "executionBatchJSON",
                        "rawLogJSON",
                        // 方案 JSON 必须随轻量装载带回（2026-09-20 真机事故根因）：
                        // 此前只带信封不带方案，重进后已完成的方案卡退化为
                        // 「已就绪」纯状态卡——方案明明在库里却永远渲染不出来。
                        "contextPlanJSON",
                        "contextPlanRunJSON"
                    ]
                    request.predicate = NSPredicate(format: "deletedAt == nil")
                    request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]
                    request.fetchLimit = limit

                    return Self.uniqueById(
                        try context.fetch(request)
                            .reversed()
                            .compactMap { $0 as? [String: Any] }
                    )
                    .compactMap { ChatMessageViewData(lightweightDictionary: $0) }
                }
            }.value
        } catch {
            logger.error("后台轻量加载消息快照失败：\(error.localizedDescription)")
            return
        }

        liveMessageCache.removeAll()
        messages = repairContextPlanDrafts(snapshots)
        await prefillDeletionStates()
    }

    /// 「就绪但方案缺」的兜底回填（2026-09-20）：轻量装载漏取 contextPlanJSON 曾致
    /// 「已就绪无方案」死卡（真机事故根因，字段已补齐）。本回填为第二道防线：仅对
    /// draftReady 终态信封（此态方案必然存在过）按托管对象直读补齐，与字典取数
    /// 通道互为校验，保证「方案在库 ⇒ 方案进视图」恒成立。失败/取消态无方案属正常，不回填。
    private func repairContextPlanDrafts(_ snapshots: [ChatMessageViewData]) -> [ChatMessageViewData] {
        func isDraftReadyEnvelope(_ json: String?) -> Bool {
            json?.contains("\"stage\":\"draftReady\"") == true
        }
        let needsRepair = snapshots.contains {
            $0.messageType == .contextPlan
                && $0.contextPlanJSON == nil
                && isDraftReadyEnvelope($0.contextPlanRunJSON)
        }
        guard needsRepair else { return snapshots }
        var repaired = snapshots
        for index in repaired.indices where
            repaired[index].messageType == .contextPlan
                && repaired[index].contextPlanJSON == nil
                && isDraftReadyEnvelope(repaired[index].contextPlanRunJSON) {
            if let draft = contextPlanDraftJSON(repaired[index].id), !draft.isEmpty {
                repaired[index].contextPlanJSON = draft
                logger.error("PLAN-DIAG 规划方案兜底回填命中：message=\(repaired[index].id)")
            } else {
                // 方案确实不在库（历史死状态）：留给对账收治转诚实失败，这里只记录
                logger.error("PLAN-DIAG 规划方案库内缺失：message=\(repaired[index].id)")
            }
        }
        return repaired
    }

    /// 加载当前会话的轻量消息：从最新消息向前扫描，遇到 4 小时间隔则截断
    func loadCurrentSessionLightweightMessagesAsync(limit: Int = 50) async {
        await CoreDataStack.shared.waitUntilReady()

        do {
            // 单次查询：按时间倒序取 limit+1 条轻量字段，多取 1 条用于判断是否还有更早消息。
            // 会话边界（4h gap）截断在内存里完成，避免原先的 3 次串行往返。
            let (sessionSnapshots, hasEarlier) = try await Task.detached(priority: .utility) {
                let context = CoreDataStack.shared.newBackgroundContext()
                return try await context.perform {
                    let request = NSFetchRequest<NSDictionary>(entityName: "ChatMessage")
                    request.resultType = .dictionaryResultType
                    request.propertiesToFetch = [
                        "id", "role", "content", "timestamp",
                        "intent", "extractedDataJSON", "isStreaming", "parentMessageId",
                        "messageType", "analysisContextJSON", "agentResultJSON",
                        "insightResultJSON", "executionBatchJSON", "rawLogJSON",
                        // 同上：方案 JSON 必须随轻量装载带回，否则重进后方案卡
                        // 退化为「已就绪」状态卡（2026-09-20 真机事故根因）。
                        "contextPlanJSON",
                        "contextPlanRunJSON"
                    ]
                    request.predicate = NSPredicate(format: "deletedAt == nil")
                    request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]
                    request.fetchLimit = limit + 1

                    let rows = Self.uniqueById(
                        (try context.fetch(request) as NSArray).compactMap { $0 as? [String: Any] }
                    )
                    var sessionRows: [[String: Any]] = []
                    var prevTimestamp: Date?
                    var hitGap = false

                    for row in rows {
                        guard let ts = row["timestamp"] as? Date else { continue }
                        if let prev = prevTimestamp, prev.timeIntervalSince(ts) > self.sessionGap {
                            hitGap = true
                            break
                        }
                        sessionRows.append(row)
                        prevTimestamp = ts
                    }
                    // 取满 limit+1 条且未被 gap 截断，说明还有更早消息；否则 hasEarlier 以是否触及 gap 为准
                    let hasEarlier = hitGap || rows.count > sessionRows.count

                    let snapshots = sessionRows
                        .compactMap { ChatMessageViewData(lightweightDictionary: $0) }
                        .sorted { $0.timestamp < $1.timestamp } // 恢复正序（旧→新）
                    return (snapshots, hasEarlier)
                }
            }.value

            guard !sessionSnapshots.isEmpty else {
                liveMessageCache.removeAll()
                messages = []
                hasEarlierSessions = false
                return
            }

            // 实体存在性（删除态预填）与缺失元数据在首屏发布前的同一个后台窗口补齐，
            // 两次取数并行进行：打开路径对 messages 只发布一次、首帧即终态，
            // 消灭「上屏后再翻转」的二次全页重算与主线程查库
            // （2026-11-05 打开卡顿治理）。
            ChatOpenPerfProbe.shared.mark("fetchDone")
            var snapshots = sessionSnapshots
            let linked = Self.collectLinkedEntityIDs(from: snapshots, idFilter: nil)
            let metadataIDs = snapshots.filter { $0.metadataState == .unloaded }.map(\.id)
            let prewarmTexts = snapshots
                .suffix(12)
                .filter { $0.role != "user" && !$0.isStreaming && !$0.content.isEmpty }
                .map(\.content)
            let prewarmer = self.responsePrewarmer
            async let existing = Self.fetchExistingEntityIDs(
                finance: linked.finance,
                tasks: linked.tasks,
                anniversaries: linked.anniversaries
            )
            async let metadataPayloads = Self.fetchMetadataPayloads(for: metadataIDs)
            async let prewarmDone: Void = Task.detached(priority: .userInitiated) {
                prewarmer?(prewarmTexts)
            }.value
            let existingIDs = await existing
            // 元数据取数失败不阻断首屏：留给行 onAppear 的懒加载通道兜底
            let metadata = (try? await metadataPayloads) ?? [:]
            _ = await prewarmDone

            Self.applyDeletionStates(to: &snapshots, linked: linked, existing: existingIDs)
            for index in snapshots.indices {
                guard let payload = metadata[snapshots[index].id],
                      snapshots[index].metadataState == .unloaded else { continue }
                snapshots[index].enrichMetadata(
                    parsedBatch: payload.parsedBatch,
                    executionBatch: payload.executionBatch,
                    analysisContext: payload.analysisContext,
                    rawLog: payload.rawLog,
                    agentResult: payload.agentResult,
                    insightResult: payload.insightResult
                )
            }
            ChatOpenPerfProbe.shared.mark("enrichDone")

            liveMessageCache.removeAll()
            messages = repairContextPlanDrafts(snapshots)
            oldestLoadedTimestamp = sessionSnapshots.first?.timestamp
            hasEarlierSessions = hasEarlier
            // 首屏装载走直接赋值（发布契约），不经 publishMessages，探针这里单独计数
            ChatOpenPerfProbe.shared.noteMessagePublish(count: snapshots.count)
            ChatOpenPerfProbe.shared.mark("published")
        } catch {
            logger.error("加载当前会话消息失败：\(error.localizedDescription)")
        }
    }

    /// 加载更早的一页消息并 prepend 到 messages 前面。
    /// 每页只取 16 条，配合顶部预取形成连续滚动，避免一次插入 30 条复杂卡片造成掉帧。
    /// 具体视口位置由 ChatScrollController 按真实 contentSize 增量保持。
    func loadEarlierSessionLightweightMessagesAsync(
        limit: Int = 16
    ) async -> ChatHistoryPageResult {
        guard let cursor = oldestLoadedTimestamp else {
            hasEarlierSessions = false
            return .loaded(0, hasEarlierMessages: false)
        }

        let fetchBatch = max(1, min(limit, 24))

        do {
            // 查询 cursor 之前最近一小页（跨会话，不截断）
            let sessionIds: [UUID] = try await Task.detached(priority: .utility) {
                let context = CoreDataStack.shared.newBackgroundContext()
                return try await context.perform {
                    let request = NSFetchRequest<NSDictionary>(entityName: "ChatMessage")
                    request.resultType = .dictionaryResultType
                    request.propertiesToFetch = ["id", "timestamp"]
                    request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                        NSPredicate(format: "timestamp < %@", cursor as NSDate),
                        NSPredicate(format: "deletedAt == nil")
                    ])
                    request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]
                    request.fetchLimit = fetchBatch

                    let rows = try context.fetch(request)
                    var seenIds = Set<UUID>()
                    return rows.compactMap { $0["id"] as? UUID }.filter { seenIds.insert($0).inserted }
                }
            }.value

            guard !sessionIds.isEmpty else {
                hasEarlierSessions = false
                return .loaded(0, hasEarlierMessages: false)
            }

            let newSnapshots: [ChatMessageViewData] = try await Task.detached(priority: .utility) {
                let context = CoreDataStack.shared.newBackgroundContext()
                return try await context.perform {
                    let request = NSFetchRequest<NSDictionary>(entityName: "ChatMessage")
                    request.resultType = .dictionaryResultType
                    request.propertiesToFetch = [
                        "id", "role", "content", "timestamp",
                        "intent", "extractedDataJSON", "isStreaming", "parentMessageId",
                        "messageType", "analysisContextJSON", "agentResultJSON",
                        "insightResultJSON", "executionBatchJSON", "rawLogJSON",
                        "contextPlanJSON",
                        "contextPlanRunJSON"
                    ]
                    request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                        NSPredicate(format: "id IN %@", sessionIds),
                        NSPredicate(format: "deletedAt == nil")
                    ])
                    request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: true)]

                    return Self.uniqueById(
                        (try context.fetch(request) as NSArray).compactMap { $0 as? [String: Any] }
                    )
                    .compactMap { ChatMessageViewData(lightweightDictionary: $0) }
                }
            }.value

            // 去重
            let existingIds = Set(messages.map(\.id))
            let uniqueNew = newSnapshots.filter { !existingIds.contains($0.id) }

            guard !uniqueNew.isEmpty else {
                // 新查到的消息都已存在，更新 hasEarlierSessions
                if let newOldest = newSnapshots.first?.timestamp {
                    oldestLoadedTimestamp = newOldest
                }
                return .loaded(0, hasEarlierMessages: hasEarlierSessions)
            }

            let earlierPrewarmTexts = uniqueNew
                .filter { $0.role != "user" && !$0.isStreaming && !$0.content.isEmpty }
                .map(\.content)
            let prewarmer = self.responsePrewarmer
            await Task.detached(priority: .utility) {
                prewarmer?(earlierPrewarmTexts)
            }.value

            messages = uniqueNew + messages
            oldestLoadedTimestamp = uniqueNew.first?.timestamp
            await prefillDeletionStates(for: uniqueNew.map(\.id))

            // 检查是否还有更早的消息
            let newEarliest = uniqueNew.first?.timestamp
            let hasEarlier = try await Task.detached(priority: .utility) {
                let context = CoreDataStack.shared.newBackgroundContext()
                return try await context.perform {
                    let countRequest = NSFetchRequest<NSNumber>(entityName: "ChatMessage")
                    countRequest.resultType = .countResultType
                    if let earliest = newEarliest {
                        countRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                            NSPredicate(format: "timestamp < %@", earliest as NSDate),
                            NSPredicate(format: "deletedAt == nil")
                        ])
                    }
                    let result = try context.fetch(countRequest)
                    return (result.first?.intValue ?? 0) > 0
                }
            }.value
            hasEarlierSessions = hasEarlier

            return .loaded(
                uniqueNew.count,
                hasEarlierMessages: hasEarlier
            )
        } catch {
            logger.error("加载更早会话失败：\(error.localizedDescription)")
            return .failed(hasEarlierMessages: hasEarlierSessions)
        }
    }
    func loadRecentMessages(limit: Int = 50) -> [ChatMessageViewData] {
        Array(messages.suffix(limit))
    }

    /// 从数据库独立查询最近 N 条消息的 DTO，不依赖内存 messages 数组
    /// 用于 AI 上下文构建，UI 列表只加载当前会话时仍可获取全局历史
    func loadRecentDTOsAsync(limit: Int = 20) async -> [ChatMessageDTO] {
        await CoreDataStack.shared.waitUntilReady()

        do {
            return try await Task.detached(priority: .utility) {
                let context = CoreDataStack.shared.newBackgroundContext()
                return try await context.perform {
                    let request = NSFetchRequest<NSDictionary>(entityName: "ChatMessage")
                    request.resultType = .dictionaryResultType
                    request.propertiesToFetch = ["id", "role", "content", "isStreaming"]
                    request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                        NSPredicate(format: "role IN %@ AND isStreaming == NO", ["user", "assistant"]),
                        NSPredicate(format: "deletedAt == nil")
                    ])
                    request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]
                    request.fetchLimit = limit

                    let dicts = Self.uniqueById(
                        (try context.fetch(request) as NSArray).compactMap { $0 as? [String: Any] }
                    )
                    return dicts.reversed().compactMap { dict -> ChatMessageDTO? in
                        guard let role = dict["role"] as? String,
                              let content = dict["content"] as? String,
                              !content.isEmpty else { return nil }
                        switch role {
                        case "user": return .user(content)
                        case "assistant": return .assistant(content)
                        default: return nil
                        }
                    }
                }
            }.value
        } catch {
            logger.error("后台加载历史 DTO 失败：\(error.localizedDescription)")
            return []
        }
    }

    // MARK: - Add

    /// 添加消息
    @discardableResult
    func addMessage(
        role: String,
        content: String,
        intent: String? = nil,
        extractedDataJSON: String? = nil,
        parentMessageId: UUID? = nil,
        todayReliefJSON: String? = nil,
        messageType: ChatMessageType = .normal
    ) -> UUID {
        let message = ChatMessage(context: context)
        message.id = UUID()
        message.role = role
        message.content = content
        message.timestamp = Date()
        message.intent = intent
        message.extractedDataJSON = extractedDataJSON
        message.isStreaming = false
        message.parentMessageId = parentMessageId
        message.todayReliefJSON = todayReliefJSON
        message.messageType = messageType.rawValue

        save()

        liveMessageCache[message.id] = message
        messages.append(ChatMessageViewData(message: message))
        return message.id
    }

    /// 流式进行中先把已核验的查询卡片挂到这条消息上：查账一完成就能看到金额与明细，
    /// 不必等整段回答写完。卡片随消息落库（每轮至多几次小写入，不是逐字写），
    /// 这样即使用户中途停止或 App 被结束，已经看过的卡片重开后仍在；正文仍由 finalizeMessage 收口。
    func attachStreamingCard(_ messageId: UUID, key: String, json: String) {
        guard let message = messageForUpdate(messageId), message.isStreaming,
              let current = messages.first(where: { $0.id == messageId }) else { return }
        var extracted: [String: String] = [:]
        if let existing = current.extractedDataJSON, let data = existing.data(using: .utf8),
           let dictionary = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            extracted = dictionary
        }
        extracted[key] = json
        guard let merged = try? JSONSerialization.data(withJSONObject: extracted),
              let mergedText = String(data: merged, encoding: .utf8) else { return }
        message.extractedDataJSON = mergedText
        save()
        updateSnapshot(messageId) { snapshot in
            snapshot.extractedDataJSON = mergedText
        }
    }

    /// 添加流式占位消息
    @discardableResult
    func addStreamingMessage(
        role: String,
        parentMessageId: UUID? = nil,
        messageType: ChatMessageType = .normal,
        extractedDataJSON: String? = nil
    ) -> UUID {
        let message = ChatMessage(context: context)
        message.id = UUID()
        message.role = role
        message.content = ""
        message.timestamp = Date()
        message.isStreaming = true
        message.parentMessageId = parentMessageId
        message.messageType = messageType.rawValue
        message.extractedDataJSON = extractedDataJSON

        save()

        liveMessageCache[message.id] = message
        messages.append(ChatMessageViewData(message: message))
        return message.id
    }

    /// 更新周期回放任务状态。任务状态和聊天消息共用一次持久化，
    /// 这样 App 被系统结束后仍能从原消息恢复，不会另起一条重复回放。
    func updatePeriodReplayJob(
        _ messageId: UUID,
        job: HoloPeriodReplayJob,
        content: String? = nil,
        isStreaming: Bool? = nil
    ) {
        guard let message = messageForUpdate(messageId) else { return }
        let jobJSON = job.json
        message.extractedDataJSON = jobJSON
        if let content {
            message.content = content
        }
        if let isStreaming {
            message.isStreaming = isStreaming
        }
        save()

        updateSnapshot(messageId) { snapshot in
            snapshot.setExtractedDataJSON(jobJSON)
            if let content {
                snapshot.content = content
            }
            if let isStreaming {
                snapshot.isStreaming = isStreaming
            }
        }
    }

    /// 报告追问血统盖章：把锚定的根报告提问与父报告 ID 写入消息的 extractedDataJSON
    /// （只动这两个 key，既有键值原样保留）。用户消息与生成中占位消息都盖——
    /// 追问在 continuationMetadata 随结果返回之前就能认出归属；父报告 ID 供
    /// 报告详情页识别「在途任务锚定的是不是自己」，重开详情页可恢复生成中反馈。
    func stampContinuationRoot(_ messageId: UUID, rootQuestion: String, parentResultID: String?) {
        guard let message = messageForUpdate(messageId) else { return }
        let existing = message.extractedDataJSON?.data(using: .utf8)
        var dict = (try? JSONDecoder().decode([String: String].self, from: existing ?? Data())) ?? [:]
        dict["continuationRoot"] = rootQuestion
        if let parentResultID {
            dict["continuationParentID"] = parentResultID
        }
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let json = String(data: data, encoding: .utf8) else { return }
        message.extractedDataJSON = json
        save()

        updateSnapshot(messageId) { snapshot in
            snapshot.setExtractedDataJSON(json)
        }
    }

    /// 查询所有仍可恢复的周期回放消息，供冷启动保护与续跑。
    func recoverablePeriodReplayJobs() -> [(messageId: UUID, job: HoloPeriodReplayJob)] {
        let request = ChatMessage.fetchRequest()
        request.predicate = NSPredicate(
            format: "messageType == %@",
            ChatMessageType.periodReplay.rawValue
        )
        request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: true)]

        let messages = DuplicateRowFilter.deduplicatingCopies((try? context.fetch(request)) ?? [])
        return messages.compactMap { message in
            guard let job = HoloPeriodReplayJob(json: message.extractedDataJSON),
                  job.state.isRecoverable else {
                return nil
            }
            return (message.id, job)
        }
    }

    /// 找到同一周期尚未结束的回放，避免重复点击创建多条任务。
    func recoverablePeriodReplayJob(
        periodType: MemoryInsightPeriodType,
        start: Date,
        end: Date
    ) -> (messageId: UUID, job: HoloPeriodReplayJob)? {
        recoverablePeriodReplayJobs().last { record in
            record.job.periodType == periodType
                && abs(record.job.periodStart.timeIntervalSince(start)) < 1
                && abs(record.job.periodEnd.timeIntervalSince(end)) < 1
        }
    }

    func periodReplayJob(messageId: UUID) -> HoloPeriodReplayJob? {
        guard let message = messageForUpdate(messageId) else { return nil }
        return HoloPeriodReplayJob(json: message.extractedDataJSON)
    }

    // MARK: - Update

    private func messageForUpdate(_ messageId: UUID) -> ChatMessage? {
        if let message = liveMessageCache[messageId] {
            return message
        }

        let request = ChatMessage.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", messageId as CVarArg)
        request.fetchLimit = 1

        guard let message = try? context.fetch(request).first else {
            return nil
        }

        liveMessageCache[messageId] = message
        return message
    }

    /// 查询单条消息的类型；不存在返回 nil。
    /// 供回前台恢复逻辑判断消息是否已是额度卡片，避免被普通进度文案覆盖。
    func messageType(for messageId: UUID) -> ChatMessageType? {
        guard let message = messageForUpdate(messageId) else { return nil }
        return ChatMessageType(rawValue: message.messageType)
    }

    /// 按云端报告血统编号（agentJobID = "cloud-<任务ID>"）反查消息。
    /// 完成推送点开时任务位已清（结果早被领取），只能从已落库的报告卡回溯消息。
    func messageIdForAgentJobID(_ agentJobID: String) -> UUID? {
        let request = NSFetchRequest<NSDictionary>(entityName: "ChatMessage")
        request.predicate = NSPredicate(
            format: "deletedAt == nil AND agentResultJSON CONTAINS %@",
            "\"agentJobID\":\"\(agentJobID)\"" as NSString
        )
        request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]
        request.fetchLimit = 1
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["id"]
        let rows = (try? context.fetch(request)) ?? []
        return rows.first?["id"] as? UUID
    }

    /// 仍在 streaming 的 Agent 分析加载态消息（intent=query_analysis 且无 analysisContext）。
    /// 这正是聊天页「深度分析中」转圈卡的渲染条件；供页面驻留对账识别悬挂候选。
    func streamingAnalysisLoadingMessages() -> [(id: UUID, timestamp: Date)] {
        let request = ChatMessage.fetchRequest()
        request.predicate = NSPredicate(
            format: "isStreaming == YES AND intent == %@ AND analysisContextJSON == nil",
            AIIntent.queryAnalysis.rawValue
        )
        let matches = DuplicateRowFilter.deduplicatingCopies((try? context.fetch(request)) ?? [])
        return matches.map { ($0.id, $0.timestamp) }
    }

    /// 更新消息内容
    /// 局部更新单条消息的 `extractedDataJSON` 指定键（如红灯确认卡点击确认/取消后的终态持久化）
    func patchExtractedDataKey(_ messageId: UUID, key: String, value: String) {
        guard let message = messageForUpdate(messageId) else { return }
        var dict: [String: String] = [:]
        if let raw = message.extractedDataJSON,
           let data = raw.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            dict = decoded
        }
        dict[key] = value
        guard let encoded = try? JSONEncoder().encode(dict),
              let jsonStr = String(data: encoded, encoding: .utf8) else { return }
        message.extractedDataJSON = jsonStr
        save()
        updateSnapshot(messageId) { snapshot in
            snapshot.setExtractedDataJSON(jsonStr)
        }
    }

    /// 局部更新单条消息的流式正文
    func updateMessage(_ messageId: UUID, content: String) {
        guard let message = messageForUpdate(messageId) else { return }
        message.content = content
        save()
        updateSnapshot(messageId) { snapshot in
            snapshot.content = content
        }
    }

    /// 结束流式状态
    /// messageType 非 nil 时一并写入（如 .userCancelled），作为持久标记供 Agent 状态同步识别。
    func finishStreaming(
        _ messageId: UUID,
        finalContent: String,
        messageType: ChatMessageType? = nil
    ) {
        guard let message = messageForUpdate(messageId) else { return }
        message.content = finalContent
        message.isStreaming = false
        if let messageType {
            message.messageType = messageType.rawValue
        }
        save()
        updateSnapshot(messageId) { snapshot in
            snapshot.content = finalContent
            snapshot.isStreaming = false
            if let messageType {
                snapshot.messageType = messageType
            }
        }
    }

    /// 原子化最终写入：结束流式 + 写入元数据，单次 save + 单次 snapshot 更新
    func finalizeMessage(
        _ messageId: UUID,
        finalContent: String,
        intent: String?,
        extractedDataJSON: String?,
        parsedBatchJSON: String?,
        executionBatchJSON: String?,
        analysisContextJSON: String? = nil,
        rawLogJSON: String? = nil,
        agentResultJSON: String? = nil,
        insightResultJSON: String? = nil,
        contextPlanJSON: String? = nil,
        contextPlanRunJSON: String? = nil,
        todayReliefJSON: String? = nil,
        messageType: ChatMessageType? = nil
    ) {
        guard let message = messageForUpdate(messageId) else { return }

        // 规划终态同进退（2026-11-02 真机事故）：消息已带终态规划信封时，迟到的
        // 定稿写不得把「已就绪+方案」拆散——nil/旧信封/迟到失败写此前会把
        // contextPlanJSON 整条抹空、留下「已就绪无方案」死卡（updateContextPlanRun
        // 早有同款单字段保护，这里把同一不变式补到整条消息定稿通道）。
        let (plannedJSON, plannedRunJSON) = resolveContextPlanWrite(
            message: message,
            incomingPlanJSON: contextPlanJSON,
            incomingRunJSON: contextPlanRunJSON
        )

        // Core Data 写入（单次 save）
        message.content = finalContent
        message.isStreaming = false
        message.intent = intent
        message.extractedDataJSON = extractedDataJSON
        message.parsedBatchJSON = parsedBatchJSON
        message.executionBatchJSON = executionBatchJSON
        message.analysisContextJSON = analysisContextJSON
        // 原始 LLM 日志不得进入 Core Data / CloudKit；内部日志使用独立本机仓库。
        message.rawLogJSON = nil
        message.agentResultJSON = agentResultJSON
        message.insightResultJSON = insightResultJSON
        message.contextPlanJSON = plannedJSON
        message.contextPlanRunJSON = plannedRunJSON
        message.todayReliefJSON = todayReliefJSON
        if let messageType {
            message.messageType = messageType.rawValue
        }
        save()

        // 解码 batch 数据（绕过 associated object 缓存）
        let decodedParsedBatch: AIParseBatch? = parsedBatchJSON.flatMap { json in
            guard let data = json.data(using: .utf8) else { return nil }
            do {
                return try JSONDecoder().decode(AIParseBatch.self, from: data)
            } catch {
                logger.error("解析 parsedBatchJSON 失败：\(error.localizedDescription)")
                return nil
            }
        }
        let decodedExecutionBatch: AIExecutionBatch? = executionBatchJSON.flatMap { json in
            guard let data = json.data(using: .utf8) else { return nil }
            do {
                return try JSONDecoder().decode(AIExecutionBatch.self, from: data)
            } catch {
                logger.error("解析 executionBatchJSON 失败：\(error.localizedDescription)")
                return nil
            }
        }

        // 解码分析上下文
        let decodedAnalysisContext: AnalysisContext? = analysisContextJSON.flatMap { json in
            guard let data = json.data(using: .utf8) else { return nil }
            do {
                return try JSONDecoder().decode(AnalysisContext.self, from: data)
            } catch {
                logger.error("解析 analysisContextJSON 失败：\(error.localizedDescription)")
                return nil
            }
        }

        // 解码 LLM 日志

        // 解码 Agent 结果
        let decodedAgentResult: HoloRenderedAgentResult? = agentResultJSON.flatMap { json in
            guard let data = json.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(HoloRenderedAgentResult.self, from: data)
        }
        let decodedInsightResult = ChatMessageViewData.decodeInsightResult(insightResultJSON)

        // 单次 snapshot 更新
        updateSnapshot(messageId) { snapshot in
            snapshot.content = finalContent
            snapshot.isStreaming = false
            snapshot.intent = intent
            snapshot.setExtractedDataJSON(extractedDataJSON)
            snapshot.parsedBatch = decodedParsedBatch
            snapshot.executionBatch = decodedExecutionBatch
            snapshot.analysisContext = decodedAnalysisContext
            snapshot.rawLog = nil
            snapshot.agentResult = decodedAgentResult
            snapshot.insightResult = decodedInsightResult
            snapshot.contextPlanJSON = plannedJSON
            snapshot.contextPlanRunJSON = plannedRunJSON
            if let messageType {
                snapshot.messageType = messageType
            }
            // finalizeMessage 已收到并解析完整元数据，当前快照可立即渲染结构化卡片。
            snapshot.metadataState = .loaded
        }
    }

    /// finalizeMessage 的规划终态裁决（2026-11-02）：决定这一笔定稿写最终落到
    /// 消息上的方案/信封字段。规则与 updateContextPlanRun 的单字段终态保护同源，
    /// 并额外守住「draftReady 必带方案」这条不变式：
    /// - 既有终态信封 + 来写为 nil / 非终态 / revision 回退 → 保留既有信封；
    ///   既有就绪态时方案一并保留（迟到写不得清空已交付方案）。
    /// - 既有 draftReady + 方案在库，来写为 failed/cancelled 且不带方案 → 整体拒绝
    /// （领取已成功的运行，迟到的失败收尾没有意义，抹掉等于毁掉已交付结果）。
    /// - 就绪孤儿（draftReady 但方案本就缺失）转诚实失败 → 放行，孤儿收治依赖此路。
    private func resolveContextPlanWrite(
        message: ChatMessage,
        incomingPlanJSON: String?,
        incomingRunJSON: String?
    ) -> (planJSON: String?, runJSON: String?) {
        guard let existingData = message.contextPlanRunJSON,
              let existing = HoloContextPlanRunController.decode(existingData),
              existing.stage.isTerminal
        else {
            return (incomingPlanJSON, incomingRunJSON) // 无终态基线：按来写直落
        }
        let incoming = incomingRunJSON.flatMap { HoloContextPlanRunController.decode($0) }

        // 已交付保护：就绪 + 方案在库，来写却要改判失败/取消并清掉方案——
        // 领取已成功的运行，迟到的失败收尾没有意义，整体拒绝保住已交付结果。
        if existing.stage == .draftReady,
           message.contextPlanJSON?.isEmpty == false,
           incomingPlanJSON == nil,
           incoming?.stage != .draftReady {
            logger.error("PLAN-DIAG 定稿写被拦截：已交付方案拒绝抹除（stage=\(existing.stage.rawValue)）")
            return (message.contextPlanJSON, existingData)
        }

        // 终态保护：nil/非终态/revision 回退的来写不得覆盖既有终态
        let isLegalAdvance = incoming?.stage.isTerminal == true
            && incoming!.stageRevision >= existing.stageRevision
        guard isLegalAdvance else {
            logger.error("PLAN-DIAG 定稿写被拦截：旧写不得回退终态（stage=\(existing.stage.rawValue)）")
            return (existing.stage == .draftReady ? message.contextPlanJSON : incomingPlanJSON, existingData)
        }

        // 合法终态推进，但就绪写不带方案：不制造新的「已就绪无方案」
        if incoming?.stage == .draftReady && incomingPlanJSON == nil,
           let kept = message.contextPlanJSON, !kept.isEmpty {
            return (kept, incomingRunJSON)
        }
        return (incomingPlanJSON, incomingRunJSON)
    }

    /// 规划运行状态的原子单字段写入（实施方案 §6.3：每次真实状态迁移原子落盘）。
    /// 运行卡的阶段推进只走这里，不与 finalizeMessage 抢整条消息的写权。
    func updateContextPlanRun(
        _ messageId: UUID,
        runJSON: String?,
        messageType: ChatMessageType? = nil
    ) {
        guard let message = messageForUpdate(messageId) else { return }
        // 终态保护（2026-09-20）：终态信封（draftReady/failed/cancelled）只允许被
        // 同终态且 revision 不回退的写覆盖；排队中的旧阶段写（VM messages 查不到
        // 消息时上层守卫失效）不得把终态改回进行中，否则运行卡永久停摆或产生
        // 「已就绪无方案」死状态。清空写（nil）同样不得覆盖终态。
        if let existingEnvelopeData = message.contextPlanRunJSON,
           let existing = HoloContextPlanRunController.decode(existingEnvelopeData),
           existing.stage.isTerminal {
            if runJSON == nil { return }
            if let incoming = HoloContextPlanRunController.decode(runJSON),
               !(incoming.stage.isTerminal && incoming.stageRevision >= existing.stageRevision) {
                return
            }
        }
        message.contextPlanRunJSON = runJSON
        if let messageType {
            message.messageType = messageType.rawValue
        }
        save()

        updateSnapshot(messageId) { snapshot in
            snapshot.contextPlanRunJSON = runJSON
            if let messageType {
                snapshot.messageType = messageType
            }
        }
    }

    /// 规划方案 JSON 回读（2026-09-20：云端领取后 ack 前的落库校验——
    /// ack 即焚不可逆，必须确认方案真的写到消息上才允许销毁云端副本）。
    func contextPlanDraftJSON(_ messageId: UUID) -> String? {
        messageForUpdate(messageId)?.contextPlanJSON
    }

    /// 规划方案「已提交存储」回读（2026-11-02，ack 即焚门禁专用）：
    /// 主上下文托管对象在 save 失败时仍保留未持久化的内存值，用它放行 ack 会
    /// 销毁云端唯一可恢复副本。这里从干净的后台上下文直读存储行——只有真正
    /// 提交成功的方案才返回非空；save 未生效时返回 nil，ack 不放行、结果留云端
    /// 由对账补领。轻量装载的孤儿兜底回填仍走上面的托管对象通道（职责不同）。
    func committedContextPlanDraftJSON(_ messageId: UUID) async -> String? {
        await CoreDataStack.shared.waitUntilReady()
        return await Task.detached(priority: .utility) {
            let context = CoreDataStack.shared.newBackgroundContext()
            return await context.perform {
                let request = NSFetchRequest<NSDictionary>(entityName: "ChatMessage")
                request.resultType = .dictionaryResultType
                request.propertiesToFetch = ["contextPlanJSON"]
                request.predicate = NSPredicate(format: "id == %@", messageId as CVarArg)
                request.fetchLimit = 1
                let row = (try? context.fetch(request))?.first as? [String: Any]
                return row?["contextPlanJSON"] as? String
            }
        }.value
    }

    /// Agent 结果 JSON 回读（D02，2026-10-04 体检：普通云分析 ack 前的落库校验，
    /// 与规划草案同规则——回执发出后云端密文副本销毁，未确认持久化就销毁 = 唯一
    /// 可恢复结果可能丢失。返回 nil 表示未落库/消息不存在，调用方不得回执销毁）。
    func agentResultJSON(_ messageId: UUID) -> String? {
        messageForUpdate(messageId)?.agentResultJSON
    }

    /// 周期回放结果 JSON 回读：云端回放 ack 前的落库校验，确认 insightResultJSON 已持久化再销毁云端副本。
    func committedInsightResultJSON(_ messageId: UUID) -> String? {
        // 只读存储快照。保存失败时主上下文仍可能持有刚写入的内容。
        let request = NSFetchRequest<NSDictionary>(entityName: "ChatMessage")
        request.resultType = .dictionaryResultType
        request.includesPendingChanges = false
        request.propertiesToFetch = ["insightResultJSON"]
        request.fetchLimit = 1
        request.predicate = NSPredicate(format: "id == %@ AND deletedAt == nil", messageId as NSUUID)
        return (try? context.fetch(request))?.first?["insightResultJSON"] as? String
    }

    /// 检查消息是否已被用户手动停止，防止云端迟到结果覆盖复活。
    func isUserCancelled(_ messageId: UUID) -> Bool {
        messageForUpdate(messageId)?.messageType == ChatMessageType.userCancelled.rawValue
    }

    /// Agent 恢复回填：按 message id 结束原 streaming 消息，并写入结构化 Agent 结果。
    /// - Returns: true = 已真实写盘；false = 消息不存在或保存失败（此时不刷新界面、不通知下游，
    ///   云端调用方据此保留任务、不发签收，下次恢复时重新领取）。
    @discardableResult
    func finalizeAgentMessage(_ messageId: UUID,
                              rendered: HoloRenderedAgentResult,
                              intent: String? = "query_analysis") -> Bool {
        let fallbackText = [rendered.title, rendered.summary]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let agentResultJSON: String?
        if let data = try? JSONEncoder().encode(rendered) {
            agentResultJSON = String(data: data, encoding: .utf8)
        } else {
            agentResultJSON = nil
        }

        let message: ChatMessage?
        if let cached = liveMessageCache[messageId] {
            message = cached
        } else {
            let request = ChatMessage.fetchRequest()
            request.predicate = NSPredicate(format: "id == %@", messageId as CVarArg)
            request.fetchLimit = 1
            message = try? context.fetch(request).first
        }
        guard let message, let agentResultJSON else { return false }

        liveMessageCache[messageId] = message
        message.content = fallbackText
        message.isStreaming = false
        message.intent = intent
        message.agentResultJSON = agentResultJSON
        guard saveReportingSuccess() else { return false }

        updateSnapshot(messageId) { snapshot in
            snapshot.content = fallbackText
            snapshot.isStreaming = false
            snapshot.intent = intent
            snapshot.agentResult = rendered
            snapshot.metadataState = .loaded
        }

        // 报告理解链路登记点（本地/云端轨道共用此落点；链路自身受开关保护）
        NotificationCenter.default.post(
            name: .agentReportDidFinalize,
            object: nil,
            userInfo: [
                "messageID": messageId,
                "rendered": rendered,
            ]
        )
        return true
    }

    /// Agent 进度同步：用持久化 job 的真实状态更新原 streaming 消息。
    func updateAgentMessageProgress(_ messageId: UUID, status: HoloAgentChatStatus) {
        let message: ChatMessage?
        if let cached = liveMessageCache[messageId] {
            message = cached
        } else {
            let request = ChatMessage.fetchRequest()
            request.predicate = NSPredicate(format: "id == %@", messageId as CVarArg)
            request.fetchLimit = 1
            message = try? context.fetch(request).first
        }
        guard let message else { return }

        liveMessageCache[messageId] = message
        // 合并执行轨迹 JSON 到 extractedDataJSON（零 CoreData Schema 变更，保留既有键如 cloudTaskID/agentJobID）
        let mergedExtractedJSON: String?
        if let trace = status.executionTrace, let traceJSON = trace.encodedJSON() {
            mergedExtractedJSON = Self.mergingExtractedDataKey(
                HoloAgentExecutionTrace.extractedDataKey,
                value: traceJSON,
                into: message.extractedDataJSON
            )
        } else {
            mergedExtractedJSON = nil
        }

        // 同状态重复写入直接跳过：进度轮询/状态同步在文案与轨迹均未变时不落库、
        // 不触发全量快照发布——Agent 等待期消息列表不会再被无谓重刷。
        let traceChanged = mergedExtractedJSON != nil && message.extractedDataJSON != mergedExtractedJSON
        guard message.content != status.messageContent
                || message.isStreaming != status.keepsMessageStreaming
                || traceChanged else { return }
        message.content = status.messageContent
        message.isStreaming = status.keepsMessageStreaming
        message.intent = "query_analysis"
        if let mergedExtractedJSON {
            message.extractedDataJSON = mergedExtractedJSON
        }
        if !status.keepsMessageStreaming {
            message.agentResultJSON = nil
        }
        save()

        updateSnapshot(messageId) { snapshot in
            snapshot.content = status.messageContent
            snapshot.isStreaming = status.keepsMessageStreaming
            snapshot.intent = "query_analysis"
            if let mergedExtractedJSON {
                snapshot.setExtractedDataJSON(mergedExtractedJSON)
            }
            if !status.keepsMessageStreaming {
                snapshot.agentResult = nil
                snapshot.metadataState = .loaded
            }
        }
    }

    /// 独立写入某条消息的轻量执行轨迹（例如日常本地快查的「已查阅 本周 14 笔餐饮」回执）。
    func saveAgentExecutionTrace(_ messageId: UUID, trace: HoloAgentExecutionTrace) {
        guard let traceJSON = trace.encodedJSON(),
              let message = messageForUpdate(messageId) else { return }
        let merged = Self.mergingExtractedDataKey(
            HoloAgentExecutionTrace.extractedDataKey,
            value: traceJSON,
            into: message.extractedDataJSON
        )
        guard message.extractedDataJSON != merged else { return }
        message.extractedDataJSON = merged
        save()
        updateSnapshot(messageId) { snapshot in
            snapshot.setExtractedDataJSON(merged)
        }
    }

    private static func mergingExtractedDataKey(
        _ key: String,
        value: String,
        into existingJSON: String?
    ) -> String? {
        var dict: [String: String] = [:]
        if let existingJSON,
           let data = existingJSON.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for (k, v) in parsed {
                if let s = v as? String {
                    dict[k] = s
                }
            }
        }
        dict[key] = value
        guard let encoded = try? JSONSerialization.data(withJSONObject: dict),
              let str = String(data: encoded, encoding: .utf8) else {
            return existingJSON
        }
        return str
    }

    /// 更新消息的意图和提取数据（含批量字段）
    func updateMessageMetadata(
        _ messageId: UUID,
        intent: String?,
        extractedDataJSON: String?,
        parsedBatchJSON: String? = nil,
        executionBatchJSON: String? = nil
    ) {
        guard let message = messageForUpdate(messageId) else { return }
        message.intent = intent
        message.extractedDataJSON = extractedDataJSON
        message.parsedBatchJSON = parsedBatchJSON
        message.executionBatchJSON = executionBatchJSON
        save()

        // 直接从 JSON 解码 batch 数据，绕过 ChatMessage 的 associated object 缓存
        // （finishStreaming 先于本方法执行，首次访问时 JSON 为 nil 会缓存 NSNull）
        let decodedParsedBatch: AIParseBatch? = parsedBatchJSON.flatMap { json in
            guard let data = json.data(using: .utf8) else { return nil }
            do {
                return try JSONDecoder().decode(AIParseBatch.self, from: data)
            } catch {
                logger.error("解析 parsedBatchJSON 失败：\(error.localizedDescription)")
                return nil
            }
        }
        let decodedExecutionBatch: AIExecutionBatch? = executionBatchJSON.flatMap { json in
            guard let data = json.data(using: .utf8) else { return nil }
            do {
                return try JSONDecoder().decode(AIExecutionBatch.self, from: data)
            } catch {
                logger.error("解析 executionBatchJSON 失败：\(error.localizedDescription)")
                return nil
            }
        }

        updateSnapshot(messageId) { snapshot in
            snapshot.intent = intent
            snapshot.extractedDataJSON = extractedDataJSON
            snapshot.parsedBatch = decodedParsedBatch
            snapshot.executionBatch = decodedExecutionBatch
        }
    }

    /// 分析查询：立即设置 intent + analysisContext，保持 isStreaming 状态
    /// 用于在流式生成前渲染 loading 卡片，避免用户看到大段原始文字
    func setAnalysisLoadingState(
        _ messageId: UUID,
        intent: String?,
        analysisContext: AnalysisContext?
    ) {
        if let message = liveMessageCache[messageId] {
            message.intent = intent
            if let analysisContext,
               let data = try? JSONEncoder().encode(analysisContext) {
                message.analysisContextJSON = String(data: data, encoding: .utf8)
            }
            save()
        }
        updateSnapshot(messageId) { snapshot in
            snapshot.intent = intent
            snapshot.analysisContext = analysisContext
        }
    }

    // MARK: - Transaction Card Refresh

    /// 刷新交易卡片显示数据（用户编辑交易后调用）
    /// 同步 Core Data 中的 executionBatchJSON + extractedDataJSON，并刷新内存快照
    func refreshTransactionCard(transactionId: UUID, replacingTransactionId: UUID? = nil) {
        let lookupId = replacingTransactionId ?? transactionId
        // 1. 找到关联此交易的消息（多卡消息按全量 ID 匹配，消息级缓存只有最后一个）
        guard let messageIndex = messages.firstIndex(where: { msg in
            let ids = msg.allLinkedEntityIds(for: .finance)
            return ids.contains(lookupId) || ids.contains(transactionId)
        }) else { return }

        let messageId = messages[messageIndex].id

        // 2. 获取更新后的交易
        guard let transaction = FinanceRepository.shared.findTransaction(by: transactionId),
              let category = transaction.category else { return }

        let (primaryCategory, subCategory) = FinanceRepository.shared.resolveCategoryNames(from: category)

        // 同步金额、类型、日期、账户、名称。
        // 日期必须写 NLDateParser 可回解的标准格式（yyyy-MM-dd HH:mm）：
        // "M月d日" 无年份回解失败，卡片会整行丢日期显示
        let updatedAmount = transaction.amount.stringValue
        let updatedType = transaction.type // "expense" / "income"
        let updatedIntent: AIIntent = updatedType == "income" ? .recordIncome : .recordExpense
        let updatedAccountName = transaction.account?.name
        let cleanedNote = InstallmentNoteSanitizer.clean(transaction.note)
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "zh_CN")
        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm"
        let updatedDate = dateFormatter.string(from: transaction.date)

        // 3. 从 Core Data 读取 ChatMessage
        let request = ChatMessage.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", messageId as CVarArg)
        request.fetchLimit = 1
        guard let message = try? context.fetch(request).first else { return }

        var updatedBatch: AIExecutionBatch?
        var updatedExtractedJSON: String?
        var updatedIntentRaw: String?
        let txIdStr = transactionId.uuidString
        let lookupIdStr = lookupId.uuidString

        // 4. 更新 executionBatchJSON（新路径）
        if let batchJSON = message.executionBatchJSON,
           let batchData = batchJSON.data(using: .utf8),
           let batch = try? JSONDecoder().decode(AIExecutionBatch.self, from: batchData) {
            let newItems = batch.items.map { item in
                guard item.linkedEntityId == lookupIdStr || item.linkedEntityId == txIdStr else { return item }
                var rd = item.renderData ?? [:]
                rd["amount"] = updatedAmount
                rd["type"] = updatedType
                rd["date"] = updatedDate
                rd["transactionDate"] = updatedDate
                rd["primaryCategory"] = primaryCategory
                rd["entityId"] = txIdStr
                rd["transactionId"] = txIdStr
                if let sub = subCategory { rd["subCategory"] = sub } else { rd.removeValue(forKey: "subCategory") }
                if let accountName = updatedAccountName, !accountName.isEmpty {
                    rd["accountName"] = accountName
                } else {
                    rd.removeValue(forKey: "accountName")
                }
                if let note = cleanedNote, !note.isEmpty {
                    rd["note"] = note
                } else {
                    rd.removeValue(forKey: "note")
                    rd.removeValue(forKey: "categoryCandidate")
                }
                return AIExecutionItem(
                    id: item.id, parseItemId: item.parseItemId, intent: updatedIntent,
                    status: item.status, summaryText: item.summaryText, renderData: rd,
                    linkedEntityType: item.linkedEntityType, linkedEntityId: txIdStr,
                    errorText: item.errorText
                )
            }
            let newBatch = AIExecutionBatch(mode: batch.mode, items: newItems, finalText: batch.finalText)
            updatedBatch = newBatch
            if let data = try? JSONEncoder().encode(newBatch),
               let str = String(data: data, encoding: .utf8) {
                message.executionBatchJSON = str
            }
        }

        // 5. 更新 extractedDataJSON（旧路径兜底）
        if let json = message.extractedDataJSON,
           let data = json.data(using: .utf8),
           var dict = try? JSONDecoder().decode([String: String].self, from: data),
           dict["transactionId"] == lookupIdStr || dict["entityId"] == lookupIdStr
               || dict["transactionId"] == txIdStr || dict["entityId"] == txIdStr
               || message.executionBatchJSON == nil {
            dict["amount"] = updatedAmount
            dict["type"] = updatedType
            dict["date"] = updatedDate
            dict["transactionDate"] = updatedDate
            dict["primaryCategory"] = primaryCategory
            dict["entityId"] = txIdStr
            dict["transactionId"] = txIdStr
            if let sub = subCategory { dict["subCategory"] = sub } else { dict.removeValue(forKey: "subCategory") }
            if let accountName = updatedAccountName, !accountName.isEmpty {
                dict["accountName"] = accountName
            } else {
                dict.removeValue(forKey: "accountName")
            }
            if let note = cleanedNote, !note.isEmpty {
                dict["note"] = note
            } else {
                dict.removeValue(forKey: "note")
                dict.removeValue(forKey: "categoryCandidate")
            }
            if let data = try? JSONEncoder().encode(dict),
               let str = String(data: data, encoding: .utf8) {
                message.extractedDataJSON = str
                updatedExtractedJSON = str
            }
        }

        if message.intent == AIIntent.recordExpense.rawValue || message.intent == AIIntent.recordIncome.rawValue {
            if updatedBatch == nil || updatedBatch?.items.count == 1 {
                message.intent = updatedIntent.rawValue
                updatedIntentRaw = updatedIntent.rawValue
            }
        }

        save()

        // 6. 单次 snapshot 更新
        updateSnapshot(messageId) { snapshot in
            if let intentRaw = updatedIntentRaw { snapshot.intent = intentRaw }
            if let batch = updatedBatch { snapshot.executionBatch = batch }
            if let json = updatedExtractedJSON { snapshot.extractedDataJSON = json }
        }
    }

    /// 刷新任务卡片显示数据（任务在任务页被改名/改期/改描述/改清单等后调用），与 refreshTransactionCard 对称
    func refreshTaskCard(taskId: UUID) {
        guard let messageIndex = messages.firstIndex(where: { msg in
            msg.allLinkedEntityIds(for: .task).contains(taskId)
        }) else { return }

        let messageId = messages[messageIndex].id
        guard let task = TodoRepository.shared.findTask(by: taskId) else { return }

        let titleText = task.title
        let dueDateText = Self.taskCardDateText(task.dueDate, isAllDay: task.isAllDay)
        let descText = task.desc?.trimmingCharacters(in: .whitespacesAndNewlines)
        let priorityText = String(task.priority)
        let listNameText = task.list?.name
        let subtaskTitles = ((task.checkItems as? Set<CheckItem>) ?? [])
            .filter { !$0.isDeleted }
            .sorted { $0.order < $1.order }
            .map(\.title)
        let reminders = Array(task.remindersSet)
        let encodedReminders = (try? JSONEncoder().encode(reminders))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"

        let applyTaskFields: (inout [String: String]) -> Void = { rd in
            rd["title"] = titleText
            rd["priority"] = priorityText
            if let desc = descText, !desc.isEmpty { rd["description"] = desc } else { rd.removeValue(forKey: "description") }
            if let dueDateText {
                rd["dueDate"] = dueDateText
                rd["userDueDate"] = Self.userDueDateText(task.dueDate, isAllDay: task.isAllDay)
            } else {
                rd.removeValue(forKey: "dueDate")
                rd.removeValue(forKey: "reminderDate")
                rd.removeValue(forKey: "userDueDate")
            }
            rd["userListName"] = listNameText ?? ""
            if let listNameText { rd["listName"] = listNameText } else { rd.removeValue(forKey: "listName") }
            rd["userSubtasks"] = subtaskTitles.joined(separator: "\n")
            rd["userReminders"] = encodedReminders
        }

        let request = ChatMessage.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", messageId as CVarArg)
        request.fetchLimit = 1
        guard let message = try? context.fetch(request).first else { return }

        var updatedBatch: AIExecutionBatch?
        var updatedExtractedJSON: String?

        if let batchJSON = message.executionBatchJSON,
           let batchData = batchJSON.data(using: .utf8),
           let batch = try? JSONDecoder().decode(AIExecutionBatch.self, from: batchData) {
            let taskIdStr = taskId.uuidString
            let newItems = batch.items.map { item in
                guard item.linkedEntityId == taskIdStr else { return item }
                var rd = item.renderData ?? [:]
                applyTaskFields(&rd)
                return AIExecutionItem(
                    id: item.id, parseItemId: item.parseItemId, intent: item.intent,
                    status: item.status, summaryText: item.summaryText, renderData: rd,
                    linkedEntityType: item.linkedEntityType, linkedEntityId: item.linkedEntityId,
                    errorText: item.errorText
                )
            }
            let newBatch = AIExecutionBatch(mode: batch.mode, items: newItems, finalText: batch.finalText)
            updatedBatch = newBatch
            if let data = try? JSONEncoder().encode(newBatch),
               let str = String(data: data, encoding: .utf8) {
                message.executionBatchJSON = str
            }
        }

        if let json = message.extractedDataJSON,
           let data = json.data(using: .utf8),
           var dict = try? JSONDecoder().decode([String: String].self, from: data),
           dict["taskId"] == taskId.uuidString || dict["entityId"] == taskId.uuidString {
            applyTaskFields(&dict)
            if let data = try? JSONEncoder().encode(dict),
               let str = String(data: data, encoding: .utf8) {
                message.extractedDataJSON = str
                updatedExtractedJSON = str
            }
        }

        save()

        updateSnapshot(messageId) { snapshot in
            if let batch = updatedBatch { snapshot.executionBatch = batch }
            if let json = updatedExtractedJSON { snapshot.extractedDataJSON = json }
        }
    }

    /// 刷新纪念日卡片显示数据（纪念日在详情页被编辑后调用），与 refreshTransactionCard 对称
    func refreshAnniversaryCard(anniversaryId: UUID) {
        guard let messageIndex = messages.firstIndex(where: { msg in
            msg.allLinkedEntityIds(for: .anniversary).contains(anniversaryId)
        }) else { return }

        let messageId = messages[messageIndex].id
        guard let anniversary = AnniversaryRepository.shared.anniversary(by: anniversaryId) else { return }

        let titleText = anniversary.title
        let typeText = anniversary.type
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "zh_CN")
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let dateText = dateFormatter.string(from: anniversary.date)

        let request = ChatMessage.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", messageId as CVarArg)
        request.fetchLimit = 1
        guard let message = try? context.fetch(request).first else { return }

        var updatedBatch: AIExecutionBatch?
        var updatedExtractedJSON: String?

        if let batchJSON = message.executionBatchJSON,
           let batchData = batchJSON.data(using: .utf8),
           let batch = try? JSONDecoder().decode(AIExecutionBatch.self, from: batchData) {
            let annIdStr = anniversaryId.uuidString
            let newItems = batch.items.map { item in
                guard item.linkedEntityId == annIdStr else { return item }
                var rd = item.renderData ?? [:]
                rd["anniversaryTitle"] = titleText
                rd["anniversaryDate"] = dateText
                rd["typeCandidate"] = typeText
                return AIExecutionItem(
                    id: item.id, parseItemId: item.parseItemId, intent: item.intent,
                    status: item.status, summaryText: item.summaryText, renderData: rd,
                    linkedEntityType: item.linkedEntityType, linkedEntityId: item.linkedEntityId,
                    errorText: item.errorText
                )
            }
            let newBatch = AIExecutionBatch(mode: batch.mode, items: newItems, finalText: batch.finalText)
            updatedBatch = newBatch
            if let data = try? JSONEncoder().encode(newBatch),
               let str = String(data: data, encoding: .utf8) {
                message.executionBatchJSON = str
            }
        }

        if let json = message.extractedDataJSON,
           let data = json.data(using: .utf8),
           var dict = try? JSONDecoder().decode([String: String].self, from: data),
           dict["anniversaryId"] == anniversaryId.uuidString || dict["entityId"] == anniversaryId.uuidString {
            dict["anniversaryTitle"] = titleText
            dict["anniversaryDate"] = dateText
            dict["typeCandidate"] = typeText
            if let data = try? JSONEncoder().encode(dict),
               let str = String(data: data, encoding: .utf8) {
                message.extractedDataJSON = str
                updatedExtractedJSON = str
            }
        }

        save()

        updateSnapshot(messageId) { snapshot in
            if let batch = updatedBatch { snapshot.executionBatch = batch }
            if let json = updatedExtractedJSON { snapshot.extractedDataJSON = json }
        }
    }

    /// 任务卡日期文本：全天任务「M月d日」，含时间任务「M月d日 HH:mm」；无日期返回 nil
    private static func taskCardDateText(_ date: Date?, isAllDay: Bool) -> String? {
        guard let date else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = isAllDay ? "M月d日" : "M月d日 HH:mm"
        return formatter.string(from: date)
    }

    private static func userDueDateText(_ date: Date?, isAllDay: Bool) -> String? {
        guard let date else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = isAllDay ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    /// 启动对账：确认路由执行期间 App 被杀，消息会停留在 confirming 中间态。
    /// 依据实体上的 AI 来源标记判断上次是否已落库：
    /// 已建实体 → 补 confirmed + 实体 ID（不重复入账）；未建 → 回 pending 供用户重新确认。
    func reconcileInterruptedConfirmations() {
        for message in messages {
            guard let batch = message.executionBatch else { continue }
            guard batch.items.contains(where: { $0.renderData?["confirmationStatus"] == "confirming" }) else { continue }

            let messageId = message.id
            let request = ChatMessage.fetchRequest()
            request.predicate = NSPredicate(format: "id == %@", messageId as CVarArg)
            request.fetchLimit = 1
            guard let stored = try? context.fetch(request).first else { continue }

            var changed = false
            let newItems = batch.items.map { item -> AIExecutionItem in
                guard var rd = item.renderData,
                      rd["confirmationStatus"] == "confirming" else { return item }

                if let tx = FinanceRepository.shared.findTransactionByAISource(
                    messageId: messageId.uuidString, itemId: item.id) {
                    rd["confirmationStatus"] = "confirmed"
                    rd["entityType"] = "finance"
                    rd["entityId"] = tx.id.uuidString
                    rd["transactionId"] = tx.id.uuidString
                    changed = true
                    return AIExecutionItem(
                        id: item.id, parseItemId: item.parseItemId, intent: item.intent,
                        status: .success, summaryText: "已记录", renderData: rd,
                        linkedEntityType: "finance", linkedEntityId: tx.id.uuidString,
                        errorText: nil
                    )
                }

                if let task = TodoRepository.shared.findTaskByAISource(
                    messageId: messageId.uuidString, itemId: item.id) {
                    rd["confirmationStatus"] = "confirmed"
                    rd["taskId"] = task.id.uuidString
                    changed = true
                    return AIExecutionItem(
                        id: item.id, parseItemId: item.parseItemId, intent: item.intent,
                        status: .success, summaryText: "已创建任务", renderData: rd,
                        linkedEntityType: "task", linkedEntityId: task.id.uuidString,
                        errorText: nil
                    )
                }

                // 实体未建：上次路由没跑完，回待确认让用户重新点
                rd["confirmationStatus"] = "pending"
                changed = true
                return AIExecutionItem(
                    id: item.id, parseItemId: item.parseItemId, intent: item.intent,
                    status: item.status, summaryText: item.summaryText, renderData: rd,
                    linkedEntityType: item.linkedEntityType, linkedEntityId: item.linkedEntityId,
                    errorText: item.errorText
                )
            }

            guard changed else { continue }
            let newBatch = AIExecutionBatch(mode: batch.mode, items: newItems, finalText: batch.finalText)
            if let data = try? JSONEncoder().encode(newBatch),
               let str = String(data: data, encoding: .utf8) {
                stored.executionBatchJSON = str
            }
            save()
            updateSnapshot(messageId) { snapshot in
                snapshot.executionBatch = newBatch
            }
            logger.info("对账完成：消息 \(messageId.uuidString, privacy: .public) 的中断确认已恢复")
        }
    }

    // MARK: - Delete

    /// 删除单条消息
    func deleteMessage(_ messageId: UUID) {
        guard let message = messageForUpdate(messageId) else { return }
        context.delete(message)
        save()
        liveMessageCache.removeValue(forKey: messageId)
        messages.removeAll { $0.id == messageId }
    }

    /// 删除一份报告对应的对话消息（回答消息 + 它的提问气泡），并发布快照
    /// 驱动聊天页同步移除。报告 Tab 的档案列表由调用方先行移除（界面先清、库后删）。
    func deleteReportMessages(reportMessageID: UUID) {
        guard let message = messageForUpdate(reportMessageID) else { return }
        let parentID = message.parentMessageId

        var removedIDs: Set<UUID> = [reportMessageID]
        context.delete(message)
        liveMessageCache.removeValue(forKey: reportMessageID)

        if let parentID, let parent = messageForUpdate(parentID) {
            context.delete(parent)
            liveMessageCache.removeValue(forKey: parentID)
            removedIDs.insert(parentID)
        }

        save()
        messages.removeAll { removedIDs.contains($0.id) }
    }

    /// 清除所有消息
    func clearAllMessages() {
        let request = ChatMessage.fetchRequest()

        do {
            let storedMessages = try context.fetch(request)
            for message in storedMessages {
                context.delete(message)
            }
        } catch {
            logger.error("清除消息前加载失败：\(error.localizedDescription)")
        }

        save()
        liveMessageCache.removeAll()
        messages.removeAll()
        logger.info("已清除所有对话消息")
    }

    // MARK: - Convert to DTO

    /// 将消息列表转换为 ChatMessageDTO 数组（用于 API 调用）
    func toDTOs(from messages: [ChatMessageViewData]) -> [ChatMessageDTO] {
        messages.compactMap(\.dto)
    }

    // MARK: - Metadata Lazy Load

    /// 元数据批量载荷：重 JSON 字段的后台解码结果
    private typealias MetadataPayload = (
        parsedBatch: AIParseBatch?,
        executionBatch: AIExecutionBatch?,
        analysisContext: AnalysisContext?,
        rawLog: LLMLog?,
        agentResult: HoloRenderedAgentResult?,
        insightResult: MemoryInsightPayload?
    )

    /// 后台批量查询并解码消息的重 JSON 字段。
    /// 首屏合并装载与行 onAppear 懒加载共用这一条通道（2026-11-05 打开卡顿治理）。
    nonisolated private static func fetchMetadataPayloads(for ids: [UUID]) async throws -> [UUID: MetadataPayload] {
        guard !ids.isEmpty else { return [:] }
        let decoded = try await Task.detached(priority: .utility) {
            let context = CoreDataStack.shared.newBackgroundContext()
            return try await context.perform {
                let request = NSFetchRequest<NSDictionary>(entityName: "ChatMessage")
                request.resultType = .dictionaryResultType
                request.propertiesToFetch = [
                    "id",
                    "parsedBatchJSON",
                    "executionBatchJSON",
                    "analysisContextJSON",
                    "rawLogJSON",
                    "agentResultJSON",
                    "insightResultJSON"
                ]
                request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                    NSPredicate(format: "id IN %@", ids),
                    NSPredicate(format: "deletedAt == nil")
                ])

                return try context.fetch(request).compactMap { dict -> (UUID, AIParseBatch?, AIExecutionBatch?, AnalysisContext?, LLMLog?, HoloRenderedAgentResult?, MemoryInsightPayload?)? in
                    guard let id = dict["id"] as? UUID else { return nil }
                    let parsedBatch = ChatMessageViewData.decodeParseBatch(dict["parsedBatchJSON"] as? String)
                    let executionBatch = ChatMessageViewData.decodeExecutionBatch(dict["executionBatchJSON"] as? String)
                    let analysisContext = ChatMessageViewData.decodeAnalysisContext(dict["analysisContextJSON"] as? String)
                    let rawLog = ChatMessageViewData.decodeRawLog(dict["rawLogJSON"] as? String)
                    let agentResult = ChatMessageViewData.decodeAgentResult(dict["agentResultJSON"] as? String)
                    let insightResult = ChatMessageViewData.decodeInsightResult(dict["insightResultJSON"] as? String)
                    return (id, parsedBatch, executionBatch, analysisContext, rawLog, agentResult, insightResult)
                }
            }
        }.value

        // 回填按 id 索引。必须 uniquingKeysWith 容重复：聊天表经 iCloud 同步与跨版本
        // 写入天然可能出现同 id 多行（5b0c0d6b1 实锤过 uniqueKeysWithValues 重复键
        // fatal 崩溃）。
        return Dictionary(
            decoded.map {
                ($0.0, (parsedBatch: $0.1, executionBatch: $0.2, analysisContext: $0.3,
                        rawLog: $0.4, agentResult: $0.5, insightResult: $0.6))
            },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// 批量加载消息的重元数据（卡片、日志等），只处理 .unloaded 状态的消息
    func loadMetadataForMessagesIfNeeded(_ ids: [UUID]) async {
        // 主线程过滤出需要加载的消息
        let toLoad = ids.filter { id in
            guard let msg = messages.first(where: { $0.id == id }) else { return false }
            return msg.metadataState == .unloaded
        }
        guard !toLoad.isEmpty else { return }

        // 先标记为 .loading 防止重复触发（批量改完只发布一次）
        updateSnapshots(toLoad) { snapshot in
            snapshot.metadataState = .loading
        }

        do {
            let decodedByID = try await Self.fetchMetadataPayloads(for: toLoad)
            // 回到主线程批量回填：全部改完后只发布一次（逐条发布=K 次全页重算）。
            updateSnapshots(Array(decodedByID.keys)) { snapshot in
                guard let payload = decodedByID[snapshot.id] else { return }
                snapshot.enrichMetadata(
                    parsedBatch: payload.parsedBatch,
                    executionBatch: payload.executionBatch,
                    analysisContext: payload.analysisContext,
                    rawLog: payload.rawLog,
                    agentResult: payload.agentResult,
                    insightResult: payload.insightResult
                )
            }
        } catch {
            logger.error("批量加载元数据失败：\(error.localizedDescription)")
            // 失败时恢复为 unloaded，允许重试（批量改完只发布一次）
            updateSnapshots(toLoad) { snapshot in
                if snapshot.metadataState == .loading {
                    snapshot.metadataState = .unloaded
                }
            }
        }
    }

    // MARK: - Orphan Cleanup

    /// 孤儿清理宽限期，对齐 Agent normalDeep budget 上限（maxWallTimeSeconds 120s）+ 安全余量。
    /// 宽限期内即使消息仍 isStreaming 也保留，避免误杀「刚启动、job 尚未落盘」的 Agent 深度分析消息。
    private nonisolated static let orphanCleanupGraceInterval: TimeInterval = 180

    /// 清理残留的 isStreaming 消息（app 启动 / 页面进入时调用）。
    ///
    /// 这些消息通常是异常残留（app 在 streaming 期间被杀或崩溃）；但刚启动的 Agent 深度分析消息
    /// 受 `orphanCleanupGraceInterval` 宽限期保护——其 job 在 Coordinator 意图识别（LLM，数秒）后才落盘，
    /// 此刻 `syncRecoverableChatMessages` 可能读不到关联 job，导致该消息不在 preserve 集合。
    /// 若立即清理，正在后台跑的 Agent 会被误判为「中断」。宽限期内跳过，留给 job 落盘与 runLoop 推进。
    ///
    /// 实现上走后台 context 的 `perform`，避免首屏期间在主线程 viewContext 上 fetch 阻塞 UI；
    /// 写回完成后回到主线程同步内存 snapshot。
    ///
    /// - Parameter now: 当前时间，默认 `Date()`；测试可注入以模拟「近期 / 超期」场景。
    func cleanupOrphanedStreamingMessagesOffMain(preserveMessageIDs: Set<UUID> = [], now: Date = Date()) async {
        await CoreDataStack.shared.waitUntilReady()
        let cleanedIDs: [UUID] = await Task.detached(priority: .utility) {
            let context = CoreDataStack.shared.newBackgroundContext()
            return await context.perform {
                let request = ChatMessage.fetchRequest()
                request.predicate = NSPredicate(format: "isStreaming == YES")
                do {
                    let orphans = try context.fetch(request)
                    let cleanable = orphans.filter { message in
                        !preserveMessageIDs.contains(message.id)
                            && now.timeIntervalSince(message.timestamp) >= Self.orphanCleanupGraceInterval
                    }
                    guard !cleanable.isEmpty else { return [] }
                    var ids: [UUID] = []
                    for message in cleanable {
                        message.isStreaming = false
                        if message.content.isEmpty {
                            message.content = "抱歉，处理时意外中断了"
                        }
                        ids.append(message.id)
                    }
                    try? context.save()
                    return ids
                } catch {
                    return []
                }
            }
        }.value

        guard !cleanedIDs.isEmpty else { return }
        // 写回已完成，回到主线程更新内存 snapshot
        let cleanedSet = Set(cleanedIDs)
        for id in cleanedSet {
            updateSnapshot(id) { snapshot in
                snapshot.isStreaming = false
                if snapshot.content.isEmpty {
                    snapshot.content = "抱歉，处理时意外中断了"
                }
            }
        }
        logger.info("孤儿 streaming 清理（后台）：清理 \(cleanedIDs.count) 条")
    }

    // MARK: - Deletion State Prefill

    /// 一次后台往返批量取回三类关联实体的「存在集合」。
    /// 三个 IN 查询合并进单个 background context.perform：存在性查询历史上
    /// 走主线程 viewContext，交易表等大表（Moze 融合后 1.2 万行）在打开路径上
    /// 会拖出可感知卡顿（2026-11-05 打开卡顿治理）。
    nonisolated private static func fetchExistingEntityIDs(
        finance: Set<UUID>,
        tasks: Set<UUID>,
        anniversaries: Set<UUID>
    ) async -> (finance: Set<UUID>, tasks: Set<UUID>, anniversaries: Set<UUID>) {
        guard !finance.isEmpty || !tasks.isEmpty || !anniversaries.isEmpty else {
            return ([], [], [])
        }
        let context = CoreDataStack.shared.newBackgroundContext()
        return await context.perform {
            (
                fetchExistingTransactionIDs(finance, in: context),
                fetchExistingNonDeletedTaskIDs(tasks, in: context),
                fetchExistingAnniversaryIDs(anniversaries, in: context)
            )
        }
    }

    /// 从快照数组收集三类关联实体 ID
    nonisolated private static func collectLinkedEntityIDs(
        from snapshots: [ChatMessageViewData],
        idFilter: Set<UUID>?
    ) -> (finance: Set<UUID>, tasks: Set<UUID>, anniversaries: Set<UUID>) {
        var finance: Set<UUID> = []
        var tasks: Set<UUID> = []
        var anniversaries: Set<UUID> = []
        for snapshot in snapshots {
            if let filter = idFilter, !filter.contains(snapshot.id) { continue }
            if let id = snapshot.resolveLinkedEntityId(for: .finance) { finance.insert(id) }
            if let id = snapshot.resolveLinkedEntityId(for: .task) { tasks.insert(id) }
            if let id = snapshot.resolveLinkedEntityId(for: .anniversary) { anniversaries.insert(id) }
        }
        return (finance, tasks, anniversaries)
    }

    /// 把存在性查询结果套用到快照（存在即未删），返回是否有变化。
    /// 实体仍在时 isEntityDeleted 恒为 false，不会写入缓存，== 判等不受扰动。
    @discardableResult
    nonisolated private static func applyDeletionStates(
        to snapshots: inout [ChatMessageViewData],
        linked: (finance: Set<UUID>, tasks: Set<UUID>, anniversaries: Set<UUID>),
        existing: (finance: Set<UUID>, tasks: Set<UUID>, anniversaries: Set<UUID>),
        idFilter: Set<UUID>? = nil
    ) -> Bool {
        var didChange = false
        for index in snapshots.indices {
            if let filter = idFilter, !filter.contains(snapshots[index].id) { continue }
            if let financeId = snapshots[index].resolveLinkedEntityId(for: .finance), linked.finance.contains(financeId) {
                let isDeleted = !existing.finance.contains(financeId)
                if snapshots[index].isEntityDeleted(for: .finance) != isDeleted {
                    snapshots[index].setDeletionState(isDeleted, for: .finance)
                    didChange = true
                }
            }
            if let taskId = snapshots[index].resolveLinkedEntityId(for: .task), linked.tasks.contains(taskId) {
                let isDeleted = !existing.tasks.contains(taskId)
                if snapshots[index].isEntityDeleted(for: .task) != isDeleted {
                    snapshots[index].setDeletionState(isDeleted, for: .task)
                    didChange = true
                }
            }
            if let anniversaryId = snapshots[index].resolveLinkedEntityId(for: .anniversary), linked.anniversaries.contains(anniversaryId) {
                let isDeleted = !existing.anniversaries.contains(anniversaryId)
                if snapshots[index].isEntityDeleted(for: .anniversary) != isDeleted {
                    snapshots[index].setDeletionState(isDeleted, for: .anniversary)
                    didChange = true
                }
            }
        }
        return didChange
    }

    /// 批量预填消息卡片的删除态缓存。
    /// 收集当前消息里关联的 finance / task / anniversary 实体 ID，一次性算好哪些卡片
    /// 对应的实体已被删除，回填到各 snapshot，避免渲染期逐条查 Core Data。
    /// 存在性查询在后台 context 完成，不占主线程。
    func prefillDeletionStates(for snapshots: [UUID]? = nil) async {
        let idFilter = snapshots.map(Set.init)
        let linked = Self.collectLinkedEntityIDs(from: messages, idFilter: idFilter)
        guard !linked.finance.isEmpty || !linked.tasks.isEmpty || !linked.anniversaries.isEmpty else { return }

        let existing = await Self.fetchExistingEntityIDs(
            finance: linked.finance,
            tasks: linked.tasks,
            anniversaries: linked.anniversaries
        )

        // await 之后重读当前快照：等待期间流式新消息等并发更新不会被旧数组覆盖
        var updatedMessages = messages
        let didChange = Self.applyDeletionStates(
            to: &updatedMessages, linked: linked, existing: existing, idFilter: idFilter
        )
        // 删除态也属于消息快照的一部分，必须通过整体赋值触发 @Published，
        // 否则 Core Data 已经删除，HoloAI 卡片却不会立即重绘。
        if didChange {
            publishMessages(updatedMessages)
        }
    }

    /// 刷新单条消息的删除态缓存（Core Data 变更命中关联实体后调用）。
    func refreshDeletionState(for messageId: UUID, affectedCategories: [EntityCategory]) {
        guard let index = messages.firstIndex(where: { $0.id == messageId }) else { return }
        var snapshot = messages[index]
        var didChange = false
        for category in affectedCategories {
            guard let entityId = snapshot.resolveLinkedEntityId(for: category) else { continue }
            let exists: Bool
            switch category {
            case .finance:
                exists = Self.fetchExistingTransactionIDs([entityId], in: CoreDataStack.shared.viewContext).contains(entityId)
            case .task:
                exists = Self.fetchExistingNonDeletedTaskIDs([entityId], in: CoreDataStack.shared.viewContext).contains(entityId)
            case .anniversary:
                exists = Self.fetchExistingAnniversaryIDs([entityId], in: CoreDataStack.shared.viewContext).contains(entityId)
            default:
                exists = true
            }
            let isDeleted = !exists
            if snapshot.isEntityDeleted(for: category) != isDeleted {
                snapshot.setDeletionState(isDeleted, for: category)
                didChange = true
            }
        }
        // 不能只修改 messages[index] 内部字段：Repository 的发布契约是替换快照，
        // 这样 ChatViewModel 才能收到变更并让 SwiftUI 立即更新卡片。
        if didChange {
            var updatedMessages = messages
            updatedMessages[index] = snapshot
            publishMessages(updatedMessages)
        }
    }

    /// 返回给定 Transaction ID 集合中「确实存在」的子集（硬删除判定：不存在即已删除）
    nonisolated private static func fetchExistingTransactionIDs(
        _ ids: Set<UUID>, in context: NSManagedObjectContext
    ) -> Set<UUID> {
        guard !ids.isEmpty else { return [] }
        let request = NSFetchRequest<NSDictionary>(entityName: "Transaction")
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["id"]
        request.predicate = NSPredicate(format: "id IN %@ AND deletedAt == nil", ids)
        let rows = (try? context.fetch(request)) ?? []
        return Set(rows.compactMap { $0["id"] as? UUID })
    }

    /// 返回给定 TodoTask ID 集合中「存在且未软删除」的子集
    nonisolated private static func fetchExistingNonDeletedTaskIDs(
        _ ids: Set<UUID>, in context: NSManagedObjectContext
    ) -> Set<UUID> {
        guard !ids.isEmpty else { return [] }
        let request = NSFetchRequest<NSDictionary>(entityName: "TodoTask")
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["id"]
        request.predicate = NSPredicate(format: "id IN %@ AND deletedAt == nil", ids)
        let rows = (try? context.fetch(request)) ?? []
        return Set(rows.compactMap { $0["id"] as? UUID })
    }

    /// 返回给定 Anniversary ID 集合中「存在且未软删除」的子集
    nonisolated private static func fetchExistingAnniversaryIDs(
        _ ids: Set<UUID>, in context: NSManagedObjectContext
    ) -> Set<UUID> {
        guard !ids.isEmpty else { return [] }
        let request = NSFetchRequest<NSDictionary>(entityName: "Anniversary")
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["id"]
        request.predicate = NSPredicate(format: "id IN %@ AND deletedAt == nil", ids)
        let rows = (try? context.fetch(request)) ?? []
        return Set(rows.compactMap { $0["id"] as? UUID })
    }

    // MARK: - Private

    private func updateSnapshot(_ messageId: UUID, mutate: (inout ChatMessageViewData) -> Void) {
        guard let index = messages.firstIndex(where: { $0.id == messageId }) else { return }
        var snapshot = messages[index]
        mutate(&snapshot)
        // 任何消息源数据变化都必须同步刷新卡片缓存，否则首屏和返回页面后的
        // ChatMessageViewData 会对同一条消息渲染出不同状态。
        snapshot.refreshDerivedState()
        var updatedMessages = messages
        updatedMessages[index] = snapshot
        publishMessages(updatedMessages)
    }

    /// 批量更新多条消息快照，全部改完后只发布一次。
    ///
    /// 每次发布都会让聊天页（订阅 @Published messages）整体重算一次，逐条发布会让
    /// 「滚动加载一批元数据」变成连续 K 次全页重算挤在同一瞬间，表现为滚动顿挫。
    /// 批量场景必须走这里，不要在循环里逐条调 updateSnapshot。
    private func updateSnapshots(_ ids: [UUID], mutate: (inout ChatMessageViewData) -> Void) {
        guard !ids.isEmpty else { return }
        var updatedMessages = messages
        var didChange = false
        for id in ids {
            guard let index = updatedMessages.firstIndex(where: { $0.id == id }) else { continue }
            var snapshot = updatedMessages[index]
            mutate(&snapshot)
            snapshot.refreshDerivedState()
            updatedMessages[index] = snapshot
            didChange = true
        }
        guard didChange else { return }
        publishMessages(updatedMessages)
    }

    /// 统一发布消息快照。
    ///
    /// ChatMessageViewData 是值类型，不能通过修改数组中的一个元素来可靠地
    /// 驱动 @Published。所有卡片状态、关联 ID 和派生数据的更新都必须走整体赋值。
    private func publishMessages(_ updatedMessages: [ChatMessageViewData]) {
        messages = updatedMessages
        ChatOpenPerfProbe.shared.noteMessagePublish(count: updatedMessages.count)
    }

    private func save() {
        _ = saveReportingSuccess()
    }

    /// 保存并返回是否真实写盘：签收会销毁云端唯一副本，调用方必须凭此结果决定能否签收
    private func saveReportingSuccess() -> Bool {
        do {
            if context.hasChanges {
                try context.save()
            }
            return true
        } catch {
            logger.error("保存消息失败：\(error.localizedDescription)")
            return false
        }
    }

    // MARK: - 报告档案（Holo AI「报告」Tab）

    /// 报告档案行的轻量 DTO：只携带列表所需字段。
    /// 深度分析的完整结果（含证据链的大 JSON）在后台解码为摘要后立即丢弃，
    /// 完整报告延迟到进详情页时再按消息 ID 取。
    nonisolated struct ReportArchiveDTO: Identifiable, Equatable, Sendable {
        enum Kind: String, Sendable {
            case deepAnalysis
            case periodReplay
        }

        let id: UUID
        let kind: Kind
        let timestamp: Date
        /// 场景归类（问句关键词本地匹配，ReportScenarioTag.classify）
        let scenarioTag: ReportScenarioTag
        let title: String?
        /// 用户发起时的原始提问（深度分析；回放为 nil）。档案卡先显示提问再显示结论。
        let question: String?
        /// 摘要三级退让：keyInsight → narrativeSummary → directAnswer
        let summary: String?
        /// 深度分析的查询范围文案；回放为周期文案
        let scopeLabel: String?
        /// 回放报告去重键（起始日|结束日，天粒度）：同一日期范围重复生成的回放
        /// 档案只展示最新一份（如「本月」与「自定义」跑了同一段日期）；深度分析为 nil
        let replayDedupeKey: String?
        let observationCount: Int
        let evidenceCount: Int
        /// 正常完成但结论为空的提示文案；有结论时为 nil。
        /// 失败的分析不进档案——失败态由聊天流的消息卡承载，档案只收真报告。
        let issueText: String?
        /// 收藏时间；nil = 未收藏。右滑收藏/取消由报告 Tab 写入。
        var favoritedAt: Date?
        /// 这份报告本身是一次追问的产物（continuationMetadata.isFollowUp）
        let isFollowUp: Bool
        /// 追问关系短标签（「继续深挖」/「调整范围」…）；非追问报告为 nil
        let followUpRelationLabel: String?

        var isFavorited: Bool { favoritedAt != nil }
    }

    /// 归档只收已完成的报告；生成中的卡片由 ChatViewModel 的消息流派生（冷启动可恢复）。
    /// 已落卡回放的周期三元组（periodType|periodStart|periodEnd，与 Job 载荷同编码）。
    /// 报告档案回填用它判断哪些洞察还没落过聊天消息。
    func periodReplayCardTriples() -> Set<String> {
        let request = NSFetchRequest<NSDictionary>(entityName: "ChatMessage")
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["extractedDataJSON"]
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(
                format: "messageType == %@ AND role == %@ AND deletedAt == nil",
                ChatMessageType.periodReplay.rawValue, "assistant"
            )
        ])
        let rows = (try? context.fetch(request) as NSArray)?.compactMap { $0 as? [String: Any] } ?? []
        var triples = Set<String>()
        for row in rows {
            guard let json = row["extractedDataJSON"] as? String,
                  let data = json.data(using: .utf8),
                  let dict = try? JSONDecoder().decode([String: String].self, from: data),
                  dict["kind"] == HoloPeriodReplayJob.payloadKind else { continue }
            triples.insert("\(dict["periodType"] ?? "")|\(dict["periodStart"] ?? "")|\(dict["periodEnd"] ?? "")")
        }
        return triples
    }

    func loadReportArchiveAsync(limit: Int = 20, offset: Int = 0) async -> [ReportArchiveDTO] {
        await CoreDataStack.shared.waitUntilReady()

        let queryAnalysisIntent = "query_analysis"
        let replayType = ChatMessageType.periodReplay.rawValue
        do {
            return try await Task.detached(priority: .utility) {
                let context = CoreDataStack.shared.newBackgroundContext()
                return try await context.perform {
                    let request = NSFetchRequest<NSDictionary>(entityName: "ChatMessage")
                    request.resultType = .dictionaryResultType
                    request.propertiesToFetch = [
                        "id", "timestamp", "messageType", "agentResultJSON",
                        "extractedDataJSON", "content", "favoritedAt"
                    ]
                    request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                        // 回放只收 assistant 报告消息：用户的请求气泡（「查看X回放」）
                        // 也是 periodReplay 类型，不排除会以「自定义范围」身份混进档案
                        NSPredicate(
                            format: "((intent == %@ AND agentResultJSON != nil) OR (messageType == %@ AND role == %@)) AND isStreaming == NO",
                            queryAnalysisIntent, replayType, "assistant"
                        ),
                        NSPredicate(format: "deletedAt == nil")
                    ])
                    request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]
                    request.fetchLimit = limit
                    request.fetchOffset = offset

                    let dicts = Self.uniqueById(
                        (try context.fetch(request) as NSArray).compactMap { $0 as? [String: Any] }
                    )
                    return dicts.compactMap { dict -> ReportArchiveDTO? in
                        Self.makeArchiveDTO(
                            id: dict["id"] as? UUID,
                            timestamp: dict["timestamp"] as? Date,
                            messageType: dict["messageType"] as? String,
                            agentResultJSON: dict["agentResultJSON"] as? String,
                            extractedDataJSON: dict["extractedDataJSON"] as? String,
                            content: dict["content"] as? String,
                            favoritedAt: dict["favoritedAt"] as? Date
                        )
                    }
                }
            }.value
        } catch {
            logger.error("加载报告档案失败：\(error.localizedDescription)")
            return []
        }
    }

    /// 收藏总数（报告 Tab 入口条计数）。
    func countFavoriteReportsAsync() async -> Int {
        await CoreDataStack.shared.waitUntilReady()
        let queryAnalysisIntent = "query_analysis"
        let replayType = ChatMessageType.periodReplay.rawValue
        return await Task.detached(priority: .utility) {
            let context = CoreDataStack.shared.newBackgroundContext()
            return await context.perform {
                let request = NSFetchRequest<NSDictionary>(entityName: "ChatMessage")
                request.resultType = .countResultType
                request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                    // 与档案列表同口径：回放只数 assistant 报告消息，用户请求气泡不计入
                    NSPredicate(
                        format: "favoritedAt != nil AND ((intent == %@ AND agentResultJSON != nil) OR (messageType == %@ AND role == %@)) AND isStreaming == NO",
                        queryAnalysisIntent, replayType, "assistant"
                    ),
                    NSPredicate(format: "deletedAt == nil")
                ])
                return (try? context.count(for: request)) ?? 0
            }
        }.value
    }

    /// 报告收藏/取消：写入 favoritedAt（非 nil 即收藏时间）。返回落库后的值。
    @discardableResult
    func setReportFavorited(_ favorited: Bool, reportMessageID: UUID) -> Date? {
        let request = ChatMessage.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", reportMessageID as CVarArg)
        request.fetchLimit = 1
        guard let message = try? context.fetch(request).first else { return nil }
        message.favoritedAt = favorited ? Date() : nil
        save()
        return message.favoritedAt
    }

    /// 收藏夹：已收藏的报告，按收藏时间倒序（最新收的在前）。
    func loadFavoriteReportsAsync() async -> [ReportArchiveDTO] {
        await CoreDataStack.shared.waitUntilReady()
        let queryAnalysisIntent = "query_analysis"
        let replayType = ChatMessageType.periodReplay.rawValue
        do {
            return try await Task.detached(priority: .utility) {
                let context = CoreDataStack.shared.newBackgroundContext()
                return try await context.perform {
                    let request = NSFetchRequest<NSDictionary>(entityName: "ChatMessage")
                    request.resultType = .dictionaryResultType
                    request.propertiesToFetch = [
                        "id", "timestamp", "messageType", "agentResultJSON",
                        "extractedDataJSON", "content", "favoritedAt"
                    ]
                    request.predicate = NSPredicate(
                        // 与档案列表同口径：回放只收 assistant 报告消息，用户请求气泡不入收藏
                        format: "favoritedAt != nil AND ((intent == %@ AND agentResultJSON != nil) OR (messageType == %@ AND role == %@)) AND isStreaming == NO",
                        queryAnalysisIntent, replayType, "assistant"
                    )
                    request.sortDescriptors = [NSSortDescriptor(key: "favoritedAt", ascending: false)]
                    request.fetchLimit = 200

                    let dicts = Self.uniqueById(
                        (try context.fetch(request) as NSArray).compactMap { $0 as? [String: Any] }
                    )
                    return dicts.compactMap { dict -> ReportArchiveDTO? in
                        Self.makeArchiveDTO(
                            id: dict["id"] as? UUID,
                            timestamp: dict["timestamp"] as? Date,
                            messageType: dict["messageType"] as? String,
                            agentResultJSON: dict["agentResultJSON"] as? String,
                            extractedDataJSON: dict["extractedDataJSON"] as? String,
                            content: dict["content"] as? String,
                            favoritedAt: dict["favoritedAt"] as? Date
                        )
                    }
                }
            }.value
        } catch {
            logger.error("加载收藏报告失败：\(error.localizedDescription)")
            return []
        }
    }

    /// 追问记录：直接追问某份报告的子报告（lineage.parentResultID 命中），
    /// 按时间倒序。SQLite 层先 CONTAINS 粗筛 parentResultID，再解码精确匹配。
    func loadFollowUpReportsAsync(parentResultID: String) async -> [ReportArchiveDTO] {
        await CoreDataStack.shared.waitUntilReady()
        let queryAnalysisIntent = "query_analysis"
        do {
            return try await Task.detached(priority: .utility) {
                let context = CoreDataStack.shared.newBackgroundContext()
                return try await context.perform {
                    let request = NSFetchRequest<NSDictionary>(entityName: "ChatMessage")
                    request.resultType = .dictionaryResultType
                    request.propertiesToFetch = [
                        "id", "timestamp", "messageType", "agentResultJSON",
                        "extractedDataJSON", "content", "favoritedAt"
                    ]
                    request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                        NSPredicate(
                            format: "intent == %@ AND agentResultJSON CONTAINS %@ AND isStreaming == NO",
                            queryAnalysisIntent, parentResultID
                        ),
                        NSPredicate(format: "deletedAt == nil")
                    ])
                    request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]
                    request.fetchLimit = 50

                    let dicts = Self.uniqueById(
                        (try context.fetch(request) as NSArray).compactMap { $0 as? [String: Any] }
                    )
                    return dicts.compactMap { dict -> ReportArchiveDTO? in
                        guard let json = dict["agentResultJSON"] as? String,
                              let data = json.data(using: .utf8),
                              let rendered = try? JSONDecoder().decode(HoloRenderedAgentResult.self, from: data),
                              rendered.failure == nil,
                              rendered.lineage?.parentResultID == parentResultID
                        else { return nil }
                        return Self.makeArchiveDTO(
                            id: dict["id"] as? UUID,
                            timestamp: dict["timestamp"] as? Date,
                            messageType: dict["messageType"] as? String,
                            agentResultJSON: json,
                            extractedDataJSON: dict["extractedDataJSON"] as? String,
                            content: dict["content"] as? String,
                            favoritedAt: dict["favoritedAt"] as? Date
                        )
                    }
                }
            }.value
        } catch {
            logger.error("加载追问记录失败：\(error.localizedDescription)")
            return []
        }
    }

    /// 按消息 ID 读回该消息的 canonical rendered（周计划上云：云端分析完成后
    /// 由 ChatViewModel 读回结果组装计划卡）。agentResultJSON 是云端结果的
    /// 权威存储；读不回或解码失败返回 nil，调用方落诚实失败卡。
    func loadRenderedResultByMessageID(_ messageID: UUID) async -> HoloRenderedAgentResult? {
        await CoreDataStack.shared.waitUntilReady()
        do {
            return try await Task.detached(priority: .utility) {
                let context = CoreDataStack.shared.newBackgroundContext()
                return try await context.perform {
                    let request = NSFetchRequest<NSDictionary>(entityName: "ChatMessage")
                    request.resultType = .dictionaryResultType
                    request.propertiesToFetch = ["agentResultJSON"]
                    request.predicate = NSPredicate(format: "id == %@ AND deletedAt == nil", messageID as CVarArg)
                    request.fetchLimit = 1
                    guard let row = try context.fetch(request).first,
                          let json = row["agentResultJSON"] as? String,
                          let data = json.data(using: .utf8),
                          let rendered = try? JSONDecoder().decode(HoloRenderedAgentResult.self, from: data)
                    else { return nil }
                    return rendered
                }
            }.value
        } catch {
            return nil
        }
    }

    /// 按 agentResultID 从消息库重读云端报告的 canonical rendered（追问方案B）。
    /// 云端结果 ack 即焚、不落本地 Job/Result 档案——消息库里的 agentResultJSON 就是它的权威存储；
    /// Runtime 追问时经此重读父报告内容，不经 UI，防篡改语义与本地档案路径一致。
    func loadRenderedResultByResultID(_ resultID: String) async -> HoloRenderedAgentResult? {
        await CoreDataStack.shared.waitUntilReady()
        do {
            return try await Task.detached(priority: .utility) {
                let context = CoreDataStack.shared.newBackgroundContext()
                return try await context.perform {
                    let request = NSFetchRequest<NSDictionary>(entityName: "ChatMessage")
                    request.resultType = .dictionaryResultType
                    request.propertiesToFetch = ["id", "agentResultJSON"]
                    // 带 key 前缀精确锚定：子报告的 lineage 里也含父任务号（parentResultID 字段），
                    // 只匹配 agentResultID 本身才不会被子报告淹没；fetchLimit 仍放宽兜底
                    request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                        NSPredicate(
                            format: "intent == %@ AND agentResultJSON CONTAINS %@ AND isStreaming == NO",
                            "query_analysis", "\"agentResultID\":\"\(resultID)\""
                        ),
                        NSPredicate(format: "deletedAt == nil")
                    ])
                    request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]
                    request.fetchLimit = 20

                    let dicts = try context.fetch(request)
                    for dict in dicts {
                        guard let json = dict["agentResultJSON"] as? String,
                              let data = json.data(using: .utf8),
                              let rendered = try? JSONDecoder().decode(HoloRenderedAgentResult.self, from: data),
                              rendered.agentResultID == resultID
                        else { continue }
                        return rendered
                    }
                    return nil
                }
            }.value
        } catch {
            logger.error("按 resultID 重读父报告失败：\(error.localizedDescription)")
            return nil
        }
    }

    /// 档案场景归类（目标闭环 §6.4）：goalScope 权威优先，其次才是问句关键词推断。
    /// 独立成函数供回归测试直接断言（存钱类目标报告不得被「预算/存」关键词归到财务）。
    nonisolated static func archiveScenarioTag(rendered: HoloRenderedAgentResult, question: String?) -> ReportScenarioTag {
        rendered.goalScope != nil ? .goal : ReportScenarioTag.classify(question: question)
    }

    /// 档案行字典 → DTO 的唯一出口（列表/搜索/收藏/追问共用）：
    /// 深度分析走 agentResultJSON 解码，回放走 content/extratedData。
    nonisolated private static func makeArchiveDTO(
        id: UUID?,
        timestamp: Date?,
        messageType: String?,
        agentResultJSON: String?,
        extractedDataJSON: String?,
        content: String?,
        favoritedAt: Date?
    ) -> ReportArchiveDTO? {
        guard let id, let timestamp else { return nil }

        if messageType == ChatMessageType.periodReplay.rawValue {
            return Self.makeReplayArchiveDTO(
                id: id,
                timestamp: timestamp,
                jobJSON: extractedDataJSON,
                content: content,
                favoritedAt: favoritedAt
            )
        }

        guard let json = agentResultJSON,
              let data = json.data(using: .utf8),
              let rendered = try? JSONDecoder().decode(HoloRenderedAgentResult.self, from: data),
              // 失败（额度耗尽/出错/被中断）不是报告，不进档案
              rendered.failure == nil
        else { return nil }

        let summary = rendered.keyInsight
            ?? rendered.narrativeSummary
            ?? rendered.directAnswer
        let question = ChatMessageRepository.cleanOptionalText(
            rendered.question ?? rendered.rootUserQuestion
        )
        return ReportArchiveDTO(
            id: id,
            kind: .deepAnalysis,
            timestamp: timestamp,
            // 目标闭环 §6.4：goalScope 是权威归类——目标报告不因「存钱/体重」关键词被归到财务/健康而在目标筛选中消失
            scenarioTag: ChatMessageRepository.archiveScenarioTag(rendered: rendered, question: question),
            title: rendered.title.isEmpty ? nil : rendered.title,
            question: question,
            summary: summary?.isEmpty == true ? nil : summary,
            scopeLabel: rendered.scope?.displayLabel,
            replayDedupeKey: nil,
            observationCount: rendered.sections.count,
            evidenceCount: rendered.evidenceReferences.count,
            issueText: rendered.emptyReason.map(Self.emptyReasonText),
            favoritedAt: favoritedAt,
            isFollowUp: rendered.continuationMetadata?.isFollowUp == true,
            followUpRelationLabel: rendered.continuationMetadata?.shortLabel
        )
    }

    /// 报告详情入口：按消息 ID 取完整消息快照（含完整分析结果）。
    /// 单行按索引 ID 查询，直接走主上下文（ViewData 的初始化限定 MainActor）。
    @MainActor
    func loadMessageViewData(id: UUID) -> ChatMessageViewData? {
        let request = ChatMessage.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@ AND deletedAt == nil", id as CVarArg)
        request.fetchLimit = 1
        guard let message = try? context.fetch(request).first else { return nil }
        return ChatMessageViewData(message: message)
    }

    nonisolated private static func makeReplayArchiveDTO(
        id: UUID,
        timestamp: Date,
        jobJSON: String?,
        content: String?,
        favoritedAt: Date? = nil
    ) -> ReportArchiveDTO? {
        let summary = content?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty == true ? nil : content
        let job = HoloPeriodReplayJob(json: jobJSON)
        return ReportArchiveDTO(
            id: id,
            kind: .periodReplay,
            timestamp: timestamp,
            scenarioTag: .replay,
            title: "周期回放",
            question: nil,
            summary: summary,
            scopeLabel: job.map { Self.replayPeriodLabel($0) },
            replayDedupeKey: job.map { Self.replayDedupeKey($0) },
            observationCount: 0,
            evidenceCount: 0,
            issueText: nil,
            favoritedAt: favoritedAt,
            isFollowUp: false,
            followUpRelationLabel: nil
        )
    }

    /// 搜索命中判定：回放对 content 精确匹配；深度分析解码后对报告字段匹配。
    nonisolated private static func archiveSearchHit(
        messageType: String?,
        agentResultJSON: String?,
        content: String?,
        keyword: String
    ) -> Bool {
        if messageType == ChatMessageType.periodReplay.rawValue {
            guard let content else { return false }
            return content.range(of: keyword, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        guard let json = agentResultJSON,
              let data = json.data(using: .utf8),
              let rendered = try? JSONDecoder().decode(HoloRenderedAgentResult.self, from: data)
        else { return false }
        return reportMatches(rendered, keyword: keyword)
    }

    nonisolated private static func cleanOptionalText(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// 报告搜索：SQLite 层先用 CONTAINS 粗筛（agentResultJSON/content 含关键词），
    /// 再在内存里对解码后的报告做精确匹配——覆盖 提问/标题/摘要/正文（观察与建议全文）。
    /// 回放按消息 content 匹配。命中正文时该报告仍按列表卡展示（摘要是核心发现）。
    func searchReportArchive(keyword: String) async -> [ReportArchiveDTO] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        await CoreDataStack.shared.waitUntilReady()

        let queryAnalysisIntent = "query_analysis"
        let replayType = ChatMessageType.periodReplay.rawValue
        do {
            return try await Task.detached(priority: .utility) {
                let context = CoreDataStack.shared.newBackgroundContext()
                return try await context.perform {
                    let request = NSFetchRequest<NSDictionary>(entityName: "ChatMessage")
                    request.resultType = .dictionaryResultType
                    request.propertiesToFetch = [
                        "id", "timestamp", "messageType", "agentResultJSON",
                        "extractedDataJSON", "content", "favoritedAt"
                    ]
                    request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                        NSPredicate(
                            // 与档案列表同口径：回放只搜 assistant 报告消息，用户请求气泡不命中
                            format: "((intent == %@ AND agentResultJSON CONTAINS[C] %@) OR (messageType == %@ AND content CONTAINS[C] %@ AND role == %@)) AND isStreaming == NO",
                            queryAnalysisIntent, trimmed, replayType, trimmed, "assistant"
                        ),
                        NSPredicate(format: "deletedAt == nil")
                    ])
                    request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]
                    request.fetchLimit = 50

                    let dicts = Self.uniqueById(
                        (try context.fetch(request) as NSArray).compactMap { $0 as? [String: Any] }
                    )
                    return dicts.compactMap { dict -> ReportArchiveDTO? in
                        guard Self.archiveSearchHit(
                            messageType: dict["messageType"] as? String,
                            agentResultJSON: dict["agentResultJSON"] as? String,
                            content: dict["content"] as? String,
                            keyword: trimmed
                        ) else { return nil }
                        return Self.makeArchiveDTO(
                            id: dict["id"] as? UUID,
                            timestamp: dict["timestamp"] as? Date,
                            messageType: dict["messageType"] as? String,
                            agentResultJSON: dict["agentResultJSON"] as? String,
                            extractedDataJSON: dict["extractedDataJSON"] as? String,
                            content: dict["content"] as? String,
                            favoritedAt: dict["favoritedAt"] as? Date
                        )
                    }
                }
            }.value
        } catch {
            logger.error("搜索报告档案失败：\(error.localizedDescription)")
            return []
        }
    }

    /// 报告文本匹配范围：提问 / 标题 / 摘要三级 / 正文（观察小节标题+全文）。
    nonisolated private static func reportMatches(_ rendered: HoloRenderedAgentResult, keyword: String) -> Bool {
        var haystacks: [String] = [
            rendered.question ?? "",
            rendered.rootUserQuestion ?? "",
            rendered.title,
            rendered.keyInsight ?? "",
            rendered.narrativeSummary ?? "",
            rendered.directAnswer ?? "",
            rendered.summary
        ]
        haystacks.append(contentsOf: rendered.sections.map { "\($0.title) \($0.body)" })
        return haystacks.contains { text in
            text.range(of: keyword, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    /// 回放档案卡称谓：按真实起止日期生成相对词，不再按 periodType 套固定标签——
    /// 旧逻辑对任何 monthly 回放都说「上月」，10 月看「上月 · 10/1–10/8」自相矛盾。
    nonisolated private static func replayPeriodLabel(_ job: HoloPeriodReplayJob) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d"
        let range = "\(formatter.string(from: job.periodStart))–\(formatter.string(from: job.periodEnd))"

        let calendar = Calendar.current
        let start = calendar.startOfDay(for: job.periodStart)
        let end = calendar.startOfDay(for: job.periodEnd)

        // 完全落在当前自然月：按起止日给旬称谓（1-10 上旬 / 11-20 中旬 / 21-末 下旬），跨旬带具体日期
        if let currentMonth = calendar.dateInterval(of: .month, for: Date()),
           currentMonth.contains(start), currentMonth.contains(end) {
            let startDay = calendar.component(.day, from: start)
            let endDay = calendar.component(.day, from: end)
            if endDay <= 10 {
                return String(localized: "本月上旬")
            }
            if startDay >= 11 && endDay <= 20 {
                return String(localized: "本月中旬")
            }
            if startDay >= 21 {
                return String(localized: "本月下旬")
            }
            return String(localized: "本月 · \(range)")
        }
        // 完全落在上一自然月才叫「上月」
        if let previousMonth = calendar.date(byAdding: .month, value: -1, to: Date())
            .flatMap({ calendar.dateInterval(of: .month, for: $0) }),
           previousMonth.contains(start), previousMonth.contains(end) {
            return String(localized: "上月 · \(range)")
        }
        switch job.periodType {
        case .daily: return String(localized: "日回放 · \(range)")
        case .weekly: return String(localized: "回放 · \(range)")
        case .monthly: return String(localized: "回放 · \(range)")
        case .quarterly: return String(localized: "上季度 · \(range)")
        case .custom: return range
        }
    }

    /// 回放去重键的天粒度日期格式（POSIX 固定格式，避免随系统语言漂移）
    nonisolated private static let replayDayKeyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    /// 回放去重键：起始日|结束日（天粒度），同键报告在档案列表只展示最新一份
    nonisolated private static func replayDedupeKey(_ job: HoloPeriodReplayJob) -> String {
        "\(replayDayKeyFormatter.string(from: job.periodStart))|\(replayDayKeyFormatter.string(from: job.periodEnd))"
    }

    nonisolated private static func emptyReasonText(_ reason: HoloAgentEmptyReason) -> String {
        switch reason {
        case .noData:
            return "所选范围内没有可用数据"
        case .unverifiable:
            return "数据未通过校验，暂无可靠结论"
        }
    }
}
