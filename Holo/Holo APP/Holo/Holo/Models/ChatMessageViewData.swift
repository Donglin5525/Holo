//
//  ChatMessageViewData.swift
//  Holo
//
//  Chat 对话消息的值类型快照
//  让 SwiftUI 渲染层不再直接依赖 Core Data 对象
//

import Foundation
import CoreData

// MARK: - EntityCategory

/// 实体类别，用于统一解析 linkedEntityId
nonisolated enum EntityCategory: Hashable, Sendable, CaseIterable {
    case finance, task, habit, thought, memoryInsight, goal, anniversary
}

// MARK: - MetadataState

/// 消息重元数据的加载状态
nonisolated enum ChatMessageMetadataState: Equatable, Sendable {
    case unavailable   // 用户消息、流式消息 — 不需要重元数据
    case unloaded      // 可能有重元数据，尚未加载
    case loading       // 正在批量加载中
    case loaded        // 已完成加载（解码结果可以为空）
}

nonisolated enum ChatMessageType: String, Codable, Sendable {
    case normal
    case goalPlanning
    case periodReplay   // 周期回放（原记忆长廊 AI 回放，迁移到聊天）
    case quotaExhausted // 免费/Plus 额度耗尽提示（非系统错误，是档位限制）
    // 用户主动停止生成。作为持久标记：重新进入页面做 Agent 状态同步时，
    // 看到此标记的消息不再因为后台 job 仍非终态而把它重新点亮成「还在分析中」，
    // 从根上切断「取消落盘」与「重新进页面同步」之间的竞态。
    case userCancelled
    // 每周生活计划（extractedData 持久 planID，卡片按台账实时状态渲染）
    case lifePlan
    // 通用个人情境方案草案（contextPlanJSON 持久 HoloContextPlanDraft）
    case contextPlan
    // 「今天减负」当日安排候选（todayReliefJSON 持久 TodayReliefCardEnvelope）
    case todayRelief
}

nonisolated struct ChatMessageViewData: Identifiable, Equatable, Sendable, Hashable {
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    /// 只比较源数据字段 + 外部预填状态。
    /// 派生缓存（cachedExtractedDataDictionary / cachedLinkedEntityIds /
    /// cachedAnalysisCards / cachedFlexibleQueryResult / cachedFlexibleQueryCard /
    /// cachedExecutionCards / cachedSingleCard / cachedSavedGoalCard）是源数据的
    /// 确定性函数，不参与相等判断——既正确（源相等则缓存相等）又更快
    /// （避免在 MessageBubbleView.equatable() 里比较大体积的卡片数组）。
    static func == (lhs: ChatMessageViewData, rhs: ChatMessageViewData) -> Bool {
        // 高频变化与廉价标量前置，快速短路；rawLog 仅用于内部日志查看器、不影响气泡渲染，不参与 UI 判等。
        lhs.id == rhs.id
            && lhs.isStreaming == rhs.isStreaming
            && lhs.metadataState == rhs.metadataState
            && lhs.showsTimestampSeparator == rhs.showsTimestampSeparator
            && lhs.showsAIHeader == rhs.showsAIHeader
            && lhs.messageType == rhs.messageType
            && lhs.content == rhs.content
            && lhs.role == rhs.role
            && lhs.timestamp == rhs.timestamp
            && lhs.intent == rhs.intent
            && lhs.parentMessageId == rhs.parentMessageId
            && lhs.cachedDeletionState == rhs.cachedDeletionState
            && lhs.extractedDataJSON == rhs.extractedDataJSON
            && lhs.contextPlanRunJSON == rhs.contextPlanRunJSON
            && lhs.todayReliefJSON == rhs.todayReliefJSON
            && lhs.parsedBatch == rhs.parsedBatch
            && lhs.executionBatch == rhs.executionBatch
            && lhs.analysisContext == rhs.analysisContext
            && lhs.agentResult == rhs.agentResult
            && lhs.insightResult == rhs.insightResult
    }
    let id: UUID
    var role: String
    var content: String
    var timestamp: Date
    var intent: String?
    var extractedDataJSON: String?
    var isStreaming: Bool
    var parentMessageId: UUID?
    var messageType: ChatMessageType
    var parsedBatch: AIParseBatch?
    var executionBatch: AIExecutionBatch?
    var analysisContext: AnalysisContext?
    var rawLog: LLMLog?
    var agentResult: HoloRenderedAgentResult?
    var insightResult: MemoryInsightPayload?
    /// 通用个人情境方案草案 JSON（原样字符串，卡片自解码 iso8601）
    var contextPlanJSON: String?
    /// 规划运行信封 JSON（HoloContextPlanRunEnvelope；运行态首帧渲染用，轻量查询直取）
    var contextPlanRunJSON: String?
    /// 「今天减负」候选最小内容 JSON（TodayReliefCardEnvelope 原样字符串，卡片自解码）
    var todayReliefJSON: String?
    private var cachedExtractedDataDictionary: [String: String]?
    private var cachedLinkedEntityIds: [EntityCategory: UUID]
    /// 关联实体的删除态缓存（预计算，避免渲染时逐条查 Core Data）
    private var cachedDeletionState: [EntityCategory: Bool] = [:]
    // MARK: - 渲染派生数据缓存
    // 把"解码 JSON / 重建卡片 / 格式化金额"等成本从滑动渲染期移到数据创建期。
    // 滑动时每条消息只读取这些缓存，不再现算，避免数据量增大后逐条掉帧。
    private var cachedAnalysisCards: [ChatCardData] = []
    private var cachedFlexibleQueryResult: FlexibleQueryResult?
    private var cachedFlexibleQueryCard: ChatCardData?
    private var cachedExecutionCards: [ChatCardData] = []
    private var cachedExecutionTextItems: [AIExecutionItem] = []
    private var cachedSingleCard: ChatCardData?
    private var cachedSavedGoalCard: GoalSavedChatCardData?
    private var cachedExecutionTrace: HoloAgentExecutionTrace?
    private var cachedThinkingTrace: ChatThinkingTrace?
    /// 是否在该消息上方显示时间分隔条（由 ChatViewModel 按相邻消息间隔预计算）。
    var showsTimestampSeparator: Bool = false
    /// 是否显示「Holo + AI」名头行（由 ChatViewModel 在消息数组变更时一次性 O(N) 预计算，
    /// 避免 ChatMessageListPane 在 ForEach 内逐行 O(N²) 重复扫描全表）。
    var showsAIHeader: Bool = true
    var metadataState: ChatMessageMetadataState

    /// 一次性 O(N) 预计算整组消息的「Holo + AI」名头行标记：
    /// 连续 Holo 普通消息并入同组，仅组首显示名头；独立类型卡前后不并组。
    nonisolated static func applyAIHeaderFlags(to messages: inout [ChatMessageViewData]) {
        var previousContinuesGroup = false
        for index in messages.indices {
            let isAI = messages[index].role != "user"
            let standalone = isStandaloneCardMessage(messages[index])
            messages[index].showsAIHeader = isAI && (!previousContinuesGroup || messages[index].showsTimestampSeparator || standalone)
            previousContinuesGroup = isAI && !standalone
        }
    }

    /// 自动静默生成的周期回放归档消息（或老版本静默回填的无父气泡回放卡）：
    /// 仅在「报告」Tab 档案展示，不插入「对话」流打断用户。
    var isSilentPeriodReplayArchive: Bool {
        guard messageType == .periodReplay, role == "assistant" else { return false }
        if periodReplayJob?.isSilent == true { return true }
        return parentMessageId == nil
    }

    private nonisolated static func isStandaloneCardMessage(_ message: ChatMessageViewData) -> Bool {
        message.messageType == .periodReplay
            || message.messageType == .quotaExhausted
            || message.messageType == .lifePlan
            || message.messageType == .contextPlan
            || message.messageType == .todayRelief
            || message.messageType == .goalPlanning
            || message.savedGoalCard != nil
            || message.isQueryAnalysis
            || !message.cachedAnalysisCards.isEmpty
            || message.cachedFlexibleQueryCard != nil
    }

    init(
        id: UUID,
        role: String,
        content: String,
        timestamp: Date,
        intent: String?,
        extractedDataJSON: String?,
        isStreaming: Bool,
        parentMessageId: UUID?,
        messageType: ChatMessageType = .normal,
        parsedBatch: AIParseBatch? = nil,
        executionBatch: AIExecutionBatch? = nil,
        analysisContext: AnalysisContext? = nil,
        rawLog: LLMLog? = nil,
        agentResult: HoloRenderedAgentResult? = nil,
        insightResult: MemoryInsightPayload? = nil,
        contextPlanJSON: String? = nil,
        contextPlanRunJSON: String? = nil,
        todayReliefJSON: String? = nil
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.timestamp = timestamp
        self.intent = intent
        self.extractedDataJSON = extractedDataJSON
        self.isStreaming = isStreaming
        self.parentMessageId = parentMessageId
        self.messageType = messageType
        self.parsedBatch = parsedBatch
        self.executionBatch = executionBatch
        self.analysisContext = analysisContext
        self.rawLog = rawLog
        self.agentResult = agentResult
        self.insightResult = insightResult
        self.contextPlanJSON = contextPlanJSON
        self.contextPlanRunJSON = contextPlanRunJSON
        self.todayReliefJSON = todayReliefJSON
        self.metadataState = .loaded
        self.cachedExtractedDataDictionary = Self.decodeExtractedData(extractedDataJSON)
        self.cachedLinkedEntityIds = Self.buildLinkedEntityIds(
            extractedDataDictionary: cachedExtractedDataDictionary,
            executionBatch: executionBatch
        )
        recomputeDerivedCardCache()
    }

    @MainActor init(message: ChatMessage) {
        self.init(
            id: message.id,
            role: message.role,
            content: message.content,
            timestamp: message.timestamp,
            intent: message.intent,
            extractedDataJSON: message.extractedDataJSON,
            isStreaming: message.isStreaming,
            parentMessageId: message.parentMessageId,
            messageType: ChatMessageType(rawValue: message.messageType) ?? .normal,
            parsedBatch: message.parsedBatch,
            executionBatch: message.executionBatch,
            analysisContext: Self.decodeAnalysisContext(message.analysisContextJSON),
            rawLog: Self.decodeRawLog(message.rawLogJSON),
            agentResult: Self.decodeAgentResult(message.agentResultJSON),
            insightResult: Self.decodeInsightResult(message.insightResultJSON),
            contextPlanJSON: message.contextPlanJSON,
            contextPlanRunJSON: message.contextPlanRunJSON,
            todayReliefJSON: message.todayReliefJSON
        )
    }

    init?(dictionary: [String: Any]) {
        guard let id = dictionary["id"] as? UUID,
              let role = dictionary["role"] as? String,
              let content = dictionary["content"] as? String,
              let timestamp = dictionary["timestamp"] as? Date,
              let isStreaming = dictionary["isStreaming"] as? Bool else {
            return nil
        }

        self.init(
            id: id,
            role: role,
            content: content,
            timestamp: timestamp,
            intent: dictionary["intent"] as? String,
            extractedDataJSON: dictionary["extractedDataJSON"] as? String,
            isStreaming: isStreaming,
            parentMessageId: dictionary["parentMessageId"] as? UUID,
            messageType: ChatMessageType(
                rawValue: dictionary["messageType"] as? String ?? ChatMessageType.normal.rawValue
            ) ?? .normal,
            parsedBatch: Self.decodeParseBatch(dictionary["parsedBatchJSON"] as? String),
            executionBatch: Self.decodeExecutionBatch(dictionary["executionBatchJSON"] as? String),
            analysisContext: Self.decodeAnalysisContext(dictionary["analysisContextJSON"] as? String),
            rawLog: Self.decodeRawLog(dictionary["rawLogJSON"] as? String),
            agentResult: Self.decodeAgentResult(dictionary["agentResultJSON"] as? String),
            insightResult: Self.decodeInsightResult(dictionary["insightResultJSON"] as? String),
            contextPlanJSON: dictionary["contextPlanJSON"] as? String,
            contextPlanRunJSON: dictionary["contextPlanRunJSON"] as? String
        )
    }

    /// 轻量初始化器：只解析首屏渲染所需字段。
    /// queryAnalysis 与 periodReplay 直接解码结构化结果，避免卡片退化成普通文字气泡。
    init?(lightweightDictionary dictionary: [String: Any]) {
        guard let id = dictionary["id"] as? UUID,
              let role = dictionary["role"] as? String,
              let content = dictionary["content"] as? String,
              let timestamp = dictionary["timestamp"] as? Date,
              let isStreaming = dictionary["isStreaming"] as? Bool else {
            return nil
        }

        self.id = id
        self.role = role
        self.content = content
        self.timestamp = timestamp
        self.intent = dictionary["intent"] as? String
        self.extractedDataJSON = dictionary["extractedDataJSON"] as? String
        self.isStreaming = isStreaming
        self.parentMessageId = dictionary["parentMessageId"] as? UUID
        self.messageType = ChatMessageType(rawValue: dictionary["messageType"] as? String ?? "normal") ?? .normal
        self.parsedBatch = nil
        self.executionBatch = Self.decodeExecutionBatch(dictionary["executionBatchJSON"] as? String)
        self.rawLog = Self.decodeRawLog(dictionary["rawLogJSON"] as? String)

        // queryAnalysis 消息直接解码 analysisContext 和 agentResult，确保首帧即可渲染卡片。
        let intentStr = dictionary["intent"] as? String
        if intentStr == AIIntent.queryAnalysis.rawValue {
            self.analysisContext = Self.decodeAnalysisContext(dictionary["analysisContextJSON"] as? String)
            self.agentResult = Self.decodeAgentResult(dictionary["agentResultJSON"] as? String)
        } else {
            self.analysisContext = nil
            self.agentResult = nil
        }
        self.insightResult = Self.decodeInsightResult(dictionary["insightResultJSON"] as? String)
        self.contextPlanJSON = dictionary["contextPlanJSON"] as? String
        self.contextPlanRunJSON = dictionary["contextPlanRunJSON"] as? String

        // 元数据状态：首屏轻量查询会带上卡片渲染和日志所需字段，避免等待滚动触发懒加载。
        let hasFetchedCardMetadata =
            dictionary.keys.contains("executionBatchJSON") ||
            dictionary.keys.contains("rawLogJSON") ||
            dictionary.keys.contains("agentResultJSON") ||
            dictionary.keys.contains("insightResultJSON")
        if role == "user" || isStreaming {
            self.metadataState = .unavailable
        } else if hasFetchedCardMetadata {
            self.metadataState = .loaded
        } else if intentStr == AIIntent.queryAnalysis.rawValue && self.analysisContext != nil {
            self.metadataState = .loaded
        } else {
            self.metadataState = .unloaded
        }

        self.cachedExtractedDataDictionary = Self.decodeExtractedData(extractedDataJSON)
        self.cachedLinkedEntityIds = Self.buildLinkedEntityIds(
            extractedDataDictionary: cachedExtractedDataDictionary,
            executionBatch: executionBatch
        )
        recomputeDerivedCardCache()
    }

    /// 批量元数据加载后填充重字段
    mutating func enrichMetadata(
        parsedBatch: AIParseBatch?,
        executionBatch: AIExecutionBatch?,
        analysisContext: AnalysisContext?,
        rawLog: LLMLog?,
        agentResult: HoloRenderedAgentResult?,
        insightResult: MemoryInsightPayload?,
        contextPlanJSON: String? = nil
    ) {
        self.parsedBatch = parsedBatch
        self.executionBatch = executionBatch
        self.analysisContext = analysisContext
        self.rawLog = rawLog
        self.agentResult = agentResult
        self.insightResult = insightResult
        self.contextPlanJSON = contextPlanJSON
        self.metadataState = .loaded
        refreshDerivedState()
    }

    // MARK: - Extracted Data

    nonisolated var extractedDataDictionary: [String: String]? {
        cachedExtractedDataDictionary
    }

    mutating func setExtractedDataJSON(_ json: String?) {
        extractedDataJSON = json
        refreshDerivedState()
    }

    /// Agent 执行步骤外显轨迹（优先取落库结果里的终态轨迹，运行/失败/快查态取 extractedDataJSON 缓存）
    nonisolated var agentExecutionTrace: HoloAgentExecutionTrace? {
        agentResult?.executionTrace ?? cachedExecutionTrace
    }

    /// 方案 A 思考与记忆/数据调用轨迹（优先读持久化快照，老历史消息自动从 memoryAttribution 兼容合成）
    nonisolated var thinkingTrace: ChatThinkingTrace? {
        if let cachedThinkingTrace {
            return cachedThinkingTrace
        }
        if let count = memoryAttributionCount {
            return ChatThinkingTrace.fromLegacyMemoryAttribution(count: count, ids: memoryAttributionIDs)
        }
        return nil
    }

    // MARK: - Memory Attribution（记忆引用署名）

    /// 本条回答实际引用的长期记忆条数（读预算缓存；无引用返回 nil）
    nonisolated var memoryAttributionCount: Int? {
        guard let countStr = cachedExtractedDataDictionary?["memoryUsedCount"],
              let count = Int(countStr), count > 0 else { return nil }
        return count
    }

    // MARK: - Report Continuation（报告追问血统）

    /// 追问锚定的根报告提问（extractedDataJSON 携带，见 ChatViewModel.sendMessage）。
    /// 用户消息用它渲染「就《报告》追问」胶囊；生成中的分析卡用它渲染血统行——
    /// 追问在生成完成前（continuationMetadata 尚未随结果返回）也能认出归属。
    nonisolated var continuationRootQuestion: String? {
        guard let root = cachedExtractedDataDictionary?["continuationRoot"],
              !root.isEmpty else { return nil }
        return root
    }

    /// 追问锚定的父报告 ID（与 continuationRoot 同章盖上；详情页用它识别在途任务归属）
    nonisolated var continuationParentResultID: String? {
        guard let id = cachedExtractedDataDictionary?["continuationParentID"],
              !id.isEmpty else { return nil }
        return id
    }

    /// 本条回答实际引用的长期记忆 ID 列表
    nonisolated var memoryAttributionIDs: [String] {
        guard let idsStr = cachedExtractedDataDictionary?["memoryUsedIDs"] else { return [] }
        return idsStr.split(separator: ",").map(String.init)
    }

    // MARK: - Analysis Cards

    /// 从 analysisContext 生成的卡片数据（读预算缓存）
    var analysisCards: [ChatCardData] {
        cachedAnalysisCards
    }

    /// 从 flexible query 结构化结果生成的查询卡片（读预算缓存）
    var flexibleQueryCard: ChatCardData? {
        cachedFlexibleQueryCard
    }

    var flexibleQueryResult: FlexibleQueryResult? {
        cachedFlexibleQueryResult
    }

    /// 从 executionBatch 构建的多卡片数据（读预算缓存）
    var executionCards: [ChatCardData] {
        cachedExecutionCards
    }

    /// 无专属卡片的执行结果仍保留在同一条消息里，包括需要说明的失败和追问。
    var executionTextItems: [AIExecutionItem] {
        cachedExecutionTextItems
    }

    /// 旧路径单卡片数据（读预算缓存）
    var singleCard: ChatCardData? {
        cachedSingleCard
    }

    /// 保存完成的目标卡片数据（读预算缓存）
    var savedGoalCard: GoalSavedChatCardData? {
        cachedSavedGoalCard
    }

    /// 是否为分析查询消息
    var isQueryAnalysis: Bool {
        guard let intentStr = intent,
              let intent = AIIntent(rawValue: intentStr) else { return false }
        return intent == .queryAnalysis
    }

    /// 是否为错误消息（AI 处理失败、超时、watchdog 中断等）
    var isError: Bool {
        content.hasPrefix("抱歉，处理时出错了") || content.hasSuffix("处理中断") || content.hasSuffix("响应超时")
    }

    /// 是否为额度耗尽提示（档位限制，区别于系统错误 isError）
    var isQuotaExhausted: Bool {
        messageType == .quotaExhausted
    }

    // 旧路径兜底：从 extractedDataJSON 解析（新项通常为 nil）
    private var linkedTransactionId: UUID? {
        guard let idStr = extractedDataDictionary?["transactionId"] else {
            return nil
        }
        return UUID(uuidString: idStr)
    }

    private var linkedTaskId: UUID? {
        guard let idStr = extractedDataDictionary?["taskId"] else {
            return nil
        }
        return UUID(uuidString: idStr)
    }

    // MARK: - Cache Invalidation

    /// 刷新所有由消息源数据派生的缓存。
    ///
    /// 卡片和关联实体 ID 必须一起更新。只更新其中一项会让卡片显示与点击目标
    /// 处于不同状态，尤其容易在确认创建或懒加载元数据后出现状态漂移。
    mutating func refreshDerivedState() {
        recomputeLinkedEntityIds()
        recomputeDerivedCardCache()
    }

    /// 重新计算缓存的关联实体 ID（由 refreshDerivedState 统一调用）
    mutating func recomputeLinkedEntityIds() {
        let oldIds = cachedLinkedEntityIds
        cachedExtractedDataDictionary = Self.decodeExtractedData(extractedDataJSON)
        cachedLinkedEntityIds = Self.buildLinkedEntityIds(
            extractedDataDictionary: cachedExtractedDataDictionary,
            executionBatch: executionBatch
        )
        // 关联实体变更时，丢弃旧的删除态缓存，待下次预填刷新
        for category in EntityCategory.allCases where cachedLinkedEntityIds[category] != oldIds[category] {
            cachedDeletionState.removeValue(forKey: category)
        }
    }

    // MARK: - Render Cache

    /// 重新预算渲染派生数据缓存。
    /// 在所有会改变源数据（analysisContext / executionBatch / extractedData /
    /// intent / role / messageType / isStreaming）的入口调用，确保渲染期读到的卡片数据始终最新。
    private mutating func recomputeDerivedCardCache() {
        cachedAnalysisCards = analysisContext.map { ChatCardData.fromAnalysisContext($0) } ?? []
        cachedFlexibleQueryResult = decodeFlexibleQueryResult()
        cachedFlexibleQueryCard = ChatCardData.fromFlexibleQueryResult(cachedFlexibleQueryResult)
        cachedExecutionCards = []
        cachedExecutionTextItems = []
        for item in executionBatch?.items ?? [] {
            if let card = ChatCardData.from(executionItem: item) {
                cachedExecutionCards.append(card)
            } else {
                cachedExecutionTextItems.append(item)
            }
        }
        cachedSingleCard = derivedSingleCard()
        cachedSavedGoalCard = derivedSavedGoalCard()
        cachedExecutionTrace = HoloAgentExecutionTrace.decode(
            from: cachedExtractedDataDictionary?[HoloAgentExecutionTrace.extractedDataKey]
        )
        cachedThinkingTrace = ChatThinkingTrace.fromJSONString(
            cachedExtractedDataDictionary?[ChatThinkingTrace.extractedDataKey]
        )
    }

    private func decodeFlexibleQueryResult() -> FlexibleQueryResult? {
        guard let json = cachedExtractedDataDictionary?["flexibleQueryResultJSON"],
              let data = json.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(FlexibleQueryResult.self, from: data)
    }

    private func derivedSingleCard() -> ChatCardData? {
        guard role != "user",
              let intentStr = intent,
              let intentValue = AIIntent(rawValue: intentStr),
              !isStreaming else {
            return nil
        }
        if executionBatch != nil && (intentValue == .checkIn || intentValue == .recordWeight) {
            return nil
        }
        return ChatCardData.from(intent: intentValue, data: cachedExtractedDataDictionary)
    }

    private func derivedSavedGoalCard() -> GoalSavedChatCardData? {
        guard role != "user",
              messageType == .goalPlanning,
              !isStreaming else {
            return nil
        }
        return GoalSavedChatCardData(dictionary: cachedExtractedDataDictionary)
    }

    // MARK: - Unified Entity Resolution

    /// 统一实体解析：新路径（executionBatch）优先，旧路径（extractedDataJSON）兜底
    nonisolated func resolveLinkedEntityId(for category: EntityCategory) -> UUID? {
        cachedLinkedEntityIds[category]
    }

    /// 该消息在某分类下关联的全部实体 ID（多卡消息每张卡各一个）。
    /// 消息级缓存 `resolveLinkedEntityId` 只保留最后一个，删除态/内容刷新须按全量匹配。
    nonisolated func allLinkedEntityIds(for category: EntityCategory) -> Set<UUID> {
        var result = Set<UUID>()
        if let batch = executionBatch {
            for item in batch.items {
                guard let idStr = item.linkedEntityId,
                      let id = UUID(uuidString: idStr),
                      Self.category(for: item.intent) == category else { continue }
                result.insert(id)
            }
        }
        if result.isEmpty, let id = resolveLinkedEntityId(for: category) {
            result.insert(id)
        }
        return result
    }

    /// 检查是否存在关联实体
    nonisolated func hasLinkedEntity(for category: EntityCategory) -> Bool {
        resolveLinkedEntityId(for: category) != nil
    }

    // MARK: - Entity Deletion State

    /// 检查关联实体是否已被删除（读预计算缓存，不再渲染期查 Core Data）
    /// - Transaction: 硬删除（不存在即为已删除）
    /// - TodoTask: 软删除（deletedFlag == true 即为已删除）
    nonisolated func isEntityDeleted(for category: EntityCategory) -> Bool {
        cachedDeletionState[category] ?? false
    }

    /// 用预计算结果刷新删除态缓存（供 Repository 批量预填 / Core Data 变更时失效）
    mutating func setDeletionState(_ isDeleted: Bool, for category: EntityCategory) {
        cachedDeletionState[category] = isDeleted
    }

    // MARK: - DTO

    var dto: ChatMessageDTO? {
        switch role {
        case "user":
            return .user(content)
        case "assistant":
            return .assistant(content)
        case "system":
            return .system(content)
        default:
            return nil
        }
    }

    // MARK: - Private Helpers

    nonisolated private func intentsForCategory(_ category: EntityCategory) -> Set<AIIntent> {
        switch category {
        case .finance: return AIIntent.financeIntents
        case .task: return AIIntent.taskIntents
        case .habit: return [.checkIn]
        case .thought: return [.createNote]
        case .memoryInsight: return [.generateMemoryInsight]
        case .goal: return []
        case .anniversary: return [.createAnniversary, .updateAnniversary]
        }
    }

    nonisolated private func legacyEntityId(for category: EntityCategory) -> UUID? {
        guard let dict = extractedDataDictionary else { return nil }
        let key: String
        switch category {
        case .finance: key = "transactionId"
        case .task: key = "taskId"
        case .habit: key = "habitId"
        case .thought: key = "thoughtId"
        case .memoryInsight: key = "entityId"
        case .goal: key = "goalId"
        case .anniversary: key = "anniversaryId"
        }
        guard let idStr = dict[key] else { return nil }
        return UUID(uuidString: idStr)
    }

    nonisolated private static func decodeExtractedData(_ json: String?) -> [String: String]? {
        guard let json,
              let data = json.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode([String: String].self, from: data)
    }

    nonisolated static func decodeParseBatch(_ json: String?) -> AIParseBatch? {
        guard let json,
              let data = json.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(AIParseBatch.self, from: data)
    }

    nonisolated static func decodeExecutionBatch(_ json: String?) -> AIExecutionBatch? {
        guard let json,
              let data = json.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(AIExecutionBatch.self, from: data)
    }

    nonisolated static func decodeAnalysisContext(_ json: String?) -> AnalysisContext? {
        guard let json,
              let data = json.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(AnalysisContext.self, from: data)
    }

    nonisolated static func decodeRawLog(_ json: String?) -> LLMLog? {
        guard let json,
              let data = json.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(LLMLog.self, from: data)
    }

    nonisolated static func decodeAgentResult(_ json: String?) -> HoloRenderedAgentResult? {
        guard let json,
              let data = json.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(HoloRenderedAgentResult.self, from: data)
    }

    nonisolated static func decodeInsightResult(_ json: String?) -> MemoryInsightPayload? {
        guard let json,
              let data = json.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(MemoryInsightPayload.self, from: data)
    }

    nonisolated private static func buildLinkedEntityIds(
        extractedDataDictionary: [String: String]?,
        executionBatch: AIExecutionBatch?
    ) -> [EntityCategory: UUID] {
        var ids: [EntityCategory: UUID] = [:]

        if let batch = executionBatch {
            for item in batch.items {
                guard let idStr = item.linkedEntityId,
                      let id = UUID(uuidString: idStr),
                      let category = category(for: item.intent) else {
                    continue
                }
                ids[category] = id
            }
        }

        for category in [EntityCategory.finance, .task, .habit, .thought, .memoryInsight, .goal] where ids[category] == nil {
            guard let id = legacyEntityId(for: category, in: extractedDataDictionary) else { continue }
            ids[category] = id
        }

        return ids
    }

    nonisolated private static func category(for intent: AIIntent) -> EntityCategory? {
        if AIIntent.financeIntents.contains(intent) { return .finance }
        if AIIntent.taskIntents.contains(intent) { return .task }
        switch intent {
        case .checkIn: return .habit
        case .createNote: return .thought
        case .generateMemoryInsight: return .memoryInsight
        case .createAnniversary, .updateAnniversary: return .anniversary
        default: return nil
        }
    }

    nonisolated private static func legacyEntityId(for category: EntityCategory, in dict: [String: String]?) -> UUID? {
        guard let dict else { return nil }
        let key: String
        switch category {
        case .finance: key = "transactionId"
        case .task: key = "taskId"
        case .habit: key = "habitId"
        case .thought: key = "thoughtId"
        case .memoryInsight: key = "entityId"
        case .goal: key = "goalId"
        case .anniversary: key = "anniversaryId"
        }
        guard let idStr = dict[key] else { return nil }
        return UUID(uuidString: idStr)
    }
}
