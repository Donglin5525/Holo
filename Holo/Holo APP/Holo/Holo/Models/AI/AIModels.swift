//
//  AIModels.swift
//  Holo
//
//  AI 模块值类型定义
//  包含意图枚举、解析结果、API DTO 和用户上下文
//

import Foundation

// MARK: - Intent

/// AI 识别的用户意图
nonisolated enum AIIntent: String, Codable, CaseIterable {
    // 记账类
    case recordExpense = "record_expense"
    case recordIncome = "record_income"
    // 预算类
    case setBudget = "set_budget"
    // 任务类
    case createTask = "create_task"
    case completeTask = "complete_task"
    case updateTask = "update_task"
    case deleteTask = "delete_task"
    /// 对「最近对话关联的任务」增删条目（加/删/改=删旧+加新）
    case modifyTaskItems = "modify_task_items"
    // 习惯类
    case checkIn = "check_in"
    // 目标类
    case updateGoalField = "update_goal_field"
    case linkTaskToGoal = "link_task_to_goal"
    case linkHabitToGoal = "link_habit_to_goal"
    case toggleGoalVisibility = "toggle_goal_visibility"
    /// 量化目标/数值习惯记一笔数值（跑量、体重、读书进度等）
    case logMetricValue = "log_metric_value"
    // 笔记类
    case createNote = "create_note"
    // 纪念日类
    case createAnniversary = "create_anniversary"
    case updateAnniversary = "update_anniversary"
    // 健康类
    case recordMood = "record_mood"
    case recordWeight = "record_weight"
    // 查询类
    case queryTasks = "query_tasks"
    case queryHabits = "query_habits"
    case queryAnalysis = "query_analysis"
    case flexibleDataQuery = "flexible_data_query"
    case query = "query"
    // 记忆回放类
    case generateMemoryInsight = "generate_memory_insight"
    // 每周生活计划类
    case weeklyPlanning = "weekly_planning"
    // 通用个人情境规划（只读 query 类；ConversationCoordinator 在写执行前分流，
    // 方案 2026-09-06-HoloAI通用个人情境理解与规划 §9.1）
    case contextualPlanning = "contextual_planning"
    // 「今天减负」当日安排整理（只读 planning；Coordinator 分流到 ReliefCoordinator，
    // 2026-10-03 实施方案 §12）
    case todayRelief = "today_relief"
    // 兜底
    case unknown = "unknown"
}

// MARK: - AIIntent Category Helpers

extension AIIntent {
    /// 未知意图值兜底为 .unknown（R44 旧客户端兼容）：后端新增意图时，旧版本
    /// 不因解码失败丢整条消息，而是按 unknown 走普通兜底，不执行任何写动作。
    /// （枚举声明的 Codable 合成会优先采用本自定义实现）
    nonisolated init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AIIntent(rawValue: raw) ?? .unknown
    }
}

extension AIIntent {
    nonisolated static let queryIntents: Set<AIIntent> = [.query, .queryTasks, .queryHabits, .queryAnalysis, .flexibleDataQuery, .contextualPlanning, .todayRelief]
    nonisolated static let taskIntents: Set<AIIntent> = [.createTask, .completeTask, .updateTask, .modifyTaskItems]
    nonisolated static let financeIntents: Set<AIIntent> = [.recordExpense, .recordIncome]

    nonisolated var isQuery: Bool { Self.queryIntents.contains(self) }
    nonisolated var isTask: Bool { Self.taskIntents.contains(self) }
    nonisolated var isFinance: Bool { Self.financeIntents.contains(self) }

    nonisolated var chatDisplayLabel: String {
        switch self {
        case .recordExpense, .recordIncome: return String(localized: "已记账")
        case .setBudget: return String(localized: "已设置预算")
        case .createTask: return String(localized: "已创建任务")
        case .completeTask: return String(localized: "已完成任务")
        case .updateTask: return String(localized: "已更新任务")
        case .modifyTaskItems: return String(localized: "已修改条目")
        case .deleteTask: return String(localized: "已删除任务")
        case .recordMood: return String(localized: "已记录心情")
        case .recordWeight: return String(localized: "已记录体重")
        case .checkIn: return String(localized: "已打卡")
        case .updateGoalField: return String(localized: "已更新目标")
        case .linkTaskToGoal, .linkHabitToGoal: return String(localized: "已关联目标")
        case .logMetricValue: return String(localized: "已记录数值")
        case .toggleGoalVisibility: return String(localized: "已更新目标可见性")
        case .createNote: return String(localized: "已记录笔记")
        case .createAnniversary: return String(localized: "已创建纪念日")
        case .updateAnniversary: return String(localized: "已更新纪念日")
        case .queryTasks: return String(localized: "任务查询")
        case .queryHabits: return String(localized: "习惯查询")
        case .queryAnalysis: return String(localized: "分析卡片")
        case .flexibleDataQuery: return String(localized: "查询卡片")
        case .generateMemoryInsight: return String(localized: "已生成回放")
        case .weeklyPlanning: return String(localized: "本周重点")
        case .contextualPlanning: return String(localized: "个人情境规划")
        case .todayRelief: return String(localized: "今天减负")
        case .unknown: return String(localized: "未识别指令")
        case .query: return String(localized: "查询")
        }
    }
}

// MARK: - LinkedEntity

/// 关联实体类型
enum LinkedEntityType: String, Codable {
    case transaction, task, habit, thought, memoryInsight, goal, anniversary
}

/// 通用实体链接
struct LinkedEntity: Codable {
    let type: LinkedEntityType
    let id: UUID
}

// MARK: - ParsedResult

/// AI 意图识别结果
nonisolated struct ParsedResult: Codable {
    let intent: AIIntent
    let confidence: Double
    let extractedData: [String: String]?
    let needsClarification: Bool
    let clarificationQuestion: String?
    let responseText: String?

    /// 高置信度阈值
    nonisolated static let highConfidenceThreshold = 0.7

    var isHighConfidence: Bool {
        confidence >= Self.highConfidenceThreshold
    }

    // MARK: - Initializers

    init(
        intent: AIIntent,
        confidence: Double,
        extractedData: [String: String]?,
        needsClarification: Bool,
        clarificationQuestion: String?,
        responseText: String?
    ) {
        self.intent = intent
        self.confidence = confidence
        self.extractedData = extractedData
        self.needsClarification = needsClarification
        self.clarificationQuestion = clarificationQuestion
        self.responseText = responseText
    }

    // LLM 可能返回 null 值字段（如 "title": null），需要过滤
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        intent = try container.decode(AIIntent.self, forKey: .intent)
        confidence = try container.decode(Double.self, forKey: .confidence)
        needsClarification = try container.decodeIfPresent(Bool.self, forKey: .needsClarification) ?? false
        clarificationQuestion = try container.decodeIfPresent(String.self, forKey: .clarificationQuestion)
        responseText = try container.decodeIfPresent(String.self, forKey: .responseText)

        // extractedData 中可能包含 null 值，先解码为 [String: String?] 再过滤
        if let rawDict = try? container.decodeIfPresent([String: String?].self, forKey: .extractedData) {
            extractedData = rawDict.compactMapValues { $0 }
        } else {
            extractedData = nil
        }
    }
}

// MARK: - Batch Models

/// 交互模式
nonisolated enum AIInteractionMode: String, Codable, Equatable {
    case singleAction = "single_action"
    case multiAction = "multi_action"
    case query = "query"
    case clarification = "clarification"
    case unknown = "unknown"
}

/// 执行状态
nonisolated enum AIExecutionStatus: String, Codable, Equatable {
    case success
    case failed
    case skipped
}

/// 单个解析项
nonisolated struct AIParseItem: Codable, Identifiable, Equatable {
    let id: String
    let intent: AIIntent
    let confidence: Double
    let extractedData: [String: String]?
    let responseText: String?
    /// 路由来源（2026-09-09 方案 §5.4）：deterministic=后端稳定层 / model=模型分类。
    /// 旧后端不下发，解码兼容为 nil。
    let routeSource: String?
    let routeReasonCode: String?

    var isHighConfidence: Bool {
        confidence >= ParsedResult.highConfidenceThreshold
    }

    init(
        id: String = UUID().uuidString,
        intent: AIIntent,
        confidence: Double,
        extractedData: [String: String]? = nil,
        responseText: String? = nil,
        routeSource: String? = nil,
        routeReasonCode: String? = nil
    ) {
        self.id = id
        self.intent = intent
        self.confidence = confidence
        self.extractedData = extractedData
        self.responseText = responseText
        self.routeSource = routeSource
        self.routeReasonCode = routeReasonCode
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        intent = try container.decode(AIIntent.self, forKey: .intent)
        confidence = try container.decode(Double.self, forKey: .confidence)
        responseText = try container.decodeIfPresent(String.self, forKey: .responseText)
        routeSource = try container.decodeIfPresent(String.self, forKey: .routeSource)
        routeReasonCode = try container.decodeIfPresent(String.self, forKey: .routeReasonCode)

        if let rawDict = try? container.decodeIfPresent([String: String?].self, forKey: .extractedData) {
            extractedData = rawDict.compactMapValues { $0 }
        } else {
            extractedData = nil
        }
    }
}

/// 批量解析结果
nonisolated struct AIParseBatch: Codable, Equatable {
    let mode: AIInteractionMode
    let items: [AIParseItem]
    let needsClarification: Bool
    let clarificationQuestion: String?
    let fallbackResponseText: String?

    init(
        mode: AIInteractionMode,
        items: [AIParseItem],
        needsClarification: Bool = false,
        clarificationQuestion: String? = nil,
        fallbackResponseText: String? = nil
    ) {
        self.mode = mode
        self.items = items
        self.needsClarification = needsClarification
        self.clarificationQuestion = clarificationQuestion
        self.fallbackResponseText = fallbackResponseText
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mode = try container.decode(AIInteractionMode.self, forKey: .mode)
        needsClarification = try container.decodeIfPresent(Bool.self, forKey: .needsClarification) ?? false
        clarificationQuestion = try container.decodeIfPresent(String.self, forKey: .clarificationQuestion)
        fallbackResponseText = try container.decodeIfPresent(String.self, forKey: .fallbackResponseText)

        if let rawItems = try? container.decodeIfPresent([AIParseItem].self, forKey: .items) {
            items = rawItems
        } else {
            items = []
        }
    }

    var first: AIParseItem? { items.first }
    var isEmpty: Bool { items.isEmpty }
}

/// 单个执行结果
nonisolated struct AIExecutionItem: Codable, Identifiable, Equatable {
    let id: String
    let parseItemId: String
    let intent: AIIntent
    let status: AIExecutionStatus
    let summaryText: String
    let renderData: [String: String]?
    let linkedEntityType: String?
    let linkedEntityId: String?
    let errorText: String?

    var didExecute: Bool {
        guard status == .success else { return false }
        switch intent {
        case .checkIn, .recordWeight, .logMetricValue:
            // 旧批次有把「请补充信息」也标为成功的记录；这两类写入成功必有关联实体。
            return linkedEntityId != nil || renderData?["entityId"] != nil || renderData?["habitId"] != nil
        default:
            return true
        }
    }
}

/// 批量执行结果
nonisolated struct AIExecutionBatch: Codable, Equatable {
    let mode: AIInteractionMode
    let items: [AIExecutionItem]
    let finalText: String
}

// MARK: - ParsedResult <-> AIParseItem Conversions

extension ParsedResult {
    var asParseItem: AIParseItem {
        AIParseItem(
            id: UUID().uuidString,
            intent: intent,
            confidence: confidence,
            extractedData: extractedData,
            responseText: responseText
        )
    }
}

extension AIParseItem {
    var asParsedResult: ParsedResult {
        ParsedResult(
            intent: intent,
            confidence: confidence,
            extractedData: extractedData,
            needsClarification: false,
            clarificationQuestion: nil,
            responseText: responseText
        )
    }
}

// MARK: - API DTO

/// OpenAI 兼容 API 消息 DTO
nonisolated struct ChatMessageDTO: Codable, Equatable {
    let role: String
    let content: String

    static func system(_ content: String) -> ChatMessageDTO {
        ChatMessageDTO(role: "system", content: content)
    }

    static func user(_ content: String) -> ChatMessageDTO {
        ChatMessageDTO(role: "user", content: content)
    }

    static func assistant(_ content: String) -> ChatMessageDTO {
        ChatMessageDTO(role: "assistant", content: content)
    }
}

/// JSON Mode 响应格式控制
nonisolated struct ResponseFormat: Codable, Equatable, Sendable {
    let type: String

    static let jsonObject = ResponseFormat(type: "json_object")
}

/// Chat Completion 请求
struct ChatCompletionRequest: Codable {
    let model: String
    let messages: [ChatMessageDTO]
    let temperature: Double?
    let maxTokens: Int?
    let stream: Bool?
    let responseFormat: ResponseFormat?

    init(model: String, messages: [ChatMessageDTO], temperature: Double? = nil, maxTokens: Int? = nil, stream: Bool? = nil, responseFormat: ResponseFormat? = nil) {
        self.model = model
        self.messages = messages
        self.temperature = temperature
        self.maxTokens = maxTokens
        self.stream = stream
        self.responseFormat = responseFormat
    }

    enum CodingKeys: String, CodingKey {
        case model, messages, temperature, stream
        case maxTokens = "max_tokens"
        case responseFormat = "response_format"
    }
}

/// Chat Completion 响应
struct ChatCompletionResponse: Codable {
    let id: String?
    let choices: [Choice]?
    let usage: Usage?

    struct Choice: Codable {
        let index: Int?
        let message: ChatMessageDTO?
        let finishReason: String?

        enum CodingKeys: String, CodingKey {
            case index, message
            case finishReason = "finish_reason"
        }
    }

    struct Usage: Codable {
        let promptTokens: Int?
        let completionTokens: Int?
        let totalTokens: Int?

        enum CodingKeys: String, CodingKey {
            case promptTokens = "prompt_tokens"
            case completionTokens = "completion_tokens"
            case totalTokens = "total_tokens"
        }
    }
}

/// SSE 流式响应块
nonisolated struct SSEChunk: Codable {
    let id: String?
    let choices: [ChunkChoice]?

    nonisolated struct ChunkChoice: Codable {
        let index: Int?
        let delta: Delta?
        let finishReason: String?

        enum CodingKeys: String, CodingKey {
            case index, delta
            case finishReason = "finish_reason"
        }
    }

    nonisolated struct Delta: Codable {
        let role: String?
        let content: String?
    }
}

// MARK: - InsightType

/// 洞察/总结类型
enum InsightType: String, CaseIterable {
    case memoryDailyReview = "memory_daily_review"
    case memoryWeeklyReplay = "memory_weekly_replay"
    case memoryMonthlyReplay = "memory_monthly_replay"
}

// MARK: - UserRecentTrend

/// 近期趋势数据，让 AI 感知历史对比
struct UserRecentTrend {
    let weekExpenseTotal: String
    let weekExpenseChange: String?
    let weekHabitCompletionRate: String?
    let weekTaskCompletedCount: Int
    let topExpenseCategory: String?
    let dailyInsightSummary: String?
}

// MARK: - UserContext

/// 用户上下文数据，传给 AI 构建个性化回复
struct UserContext {
    let todayDate: String
    let transactions: TransactionSummary
    let habits: HabitSummary
    let tasks: TaskSummary
    let thoughts: ThoughtSummary
    let accounts: AccountSummary
    let profileContext: String?
    /// 结构化 profile snapshot（由 HoloProfileSnapshotBuilder 解析）
    let profileSnapshot: HoloProfileSnapshot?
    let recentTrend: UserRecentTrend?
    let goalContext: String?
    var dataCoverage: HoloMemoryDataCoverage?
    var memorySummary: HoloMemoryPromptSummary?
    /// 最近对话关联的任务（供意图识别注入「备忘单」+ modifyTaskItems 补 taskId）
    var recentLinkedTask: RecentLinkedTaskSummary? = nil
    /// 全量纪念日事实（每条一行：标题+日期+下一次/倒计时），供意图识别与对话回复共用；无则空
    var anniversaryLines: [String] = []
    /// 当前 Matter 最小快照（scoped Chat 普通回答生成前注入；§8.6，nil = 非 Matter 对话）
    var matterSnapshot: HoloMatterPromptSnapshot? = nil
    /// 从桌面小组件「追问 Holo」或洞察卡片挂载的完整发现上下文（一次性消费；nil = 非洞察追问）
    var insightFollowUp: HoloInsightFollowUpContext? = nil

    /// 空上下文（分析查询不需要即时上下文）
    static let empty = UserContext(
        todayDate: "",
        transactions: TransactionSummary(todayExpense: "", todayIncome: "", recentTransactions: []),
        habits: HabitSummary(totalActive: 0, todayCompleted: 0, todayTotal: 0, todayNegativeChecked: 0, todayNegativeTotal: 0, recentCheckIns: [], activeHabitNames: [], focusSummaries: [], focusTopicLines: []),
        tasks: TaskSummary(dueToday: 0, completedToday: 0, overdueCount: 0, recentTasks: [], activeTaskSummaries: []),
        thoughts: ThoughtSummary(recentThoughts: [], totalThoughts: 0),
        accounts: AccountSummary(accountList: "", defaultAccountName: ""),
        profileContext: nil,
        profileSnapshot: nil,
        recentTrend: nil,
        goalContext: nil,
        dataCoverage: nil,
        memorySummary: nil,
        recentLinkedTask: nil
    )
}

/// 最近对话关联的任务摘要
/// - 用途1：意图识别阶段注入「备忘单」，让 AI 知道用户在说哪个任务、现有条目确切名称
/// - 用途2：modifyTaskItems 执行时补 taskId（确定性，不让 AI 出 id）
struct RecentLinkedTaskSummary {
    let taskId: UUID
    let title: String
    /// 现有条目标题（按 order 排序），供 remove 时精确引用
    let itemTitles: [String]
}

/// 桌面小组件「追问 Holo」或洞察入口挂载的完整发现上下文
/// 由主 App 按 insightId 从 CoreData 反查组装，避免只靠小组件截断标题让 AI 盲猜。
nonisolated struct HoloInsightFollowUpContext: Equatable, Sendable {
    nonisolated struct CardDigest: Equatable, Sendable {
        let title: String
        let body: String
    }

    let insightID: UUID
    let periodLabel: String
    let periodRange: String
    let title: String
    let summary: String
    let cards: [CardDigest]

    /// 输入栏承接条使用的 1 行内容预览（优先取首卡正文，无则回退总摘要）
    var previewBody: String {
        if let firstBody = cards.first?.body.trimmingCharacters(in: .whitespacesAndNewlines),
           !firstBody.isEmpty {
            return firstBody
        }
        return summary.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 供云端深度分析（runCloudOnlyAnalysis.parentReportBrief）复用的背景简报
    func makeCloudAnalysisBrief() -> String {
        var lines: [String] = [
            "【追问来源：记忆洞察（\(periodLabel) · \(periodRange)）】",
            "· 发现标题：\(title)"
        ]
        let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSummary.isEmpty {
            lines.append("· 洞察摘要：\(trimmedSummary)")
        }
        if !cards.isEmpty {
            lines.append("· 洞察卡片内容（背景指代用，涉及具体统计时须重新查工具取证）：")
            for card in cards.prefix(6) {
                let body = card.body.count > 180 ? String(card.body.prefix(180)) + "…" : card.body
                lines.append("  - \(card.title)：\(body)")
            }
        }
        let joined = lines.joined(separator: "\n")
        return joined.count > 1600 ? String(joined.prefix(1600)) + "…" : joined
    }
}

/// 交易摘要
struct TransactionSummary {
    let todayExpense: String
    let todayIncome: String
    let recentTransactions: [String]
}

/// 账户摘要
struct AccountSummary {
    /// 可读的账户列表，如 "现金(默认)、微信、支付宝、储蓄卡"
    let accountList: String
    /// 默认账户名称
    let defaultAccountName: String
}

/// 习惯摘要
struct HabitSummary {
    let totalActive: Int
    let todayCompleted: Int         // 正向打卡型习惯今日已打卡数
    let todayTotal: Int             // 正向打卡型习惯总数
    let todayNegativeChecked: Int   // 负向打卡型习惯今日已发生数
    let todayNegativeTotal: Int     // 负向打卡型习惯总数
    let recentCheckIns: [String]
    let activeHabitNames: [String]
    let focusSummaries: [HabitFocusSummary]
    let focusTopicLines: [String]
}

/// 任务摘要
struct TaskSummary {
    let dueToday: Int           // 今日到期任务数（含已完成和未完成）
    let completedToday: Int     // 今日完成任务数（不限截止日期）
    let overdueCount: Int       // 逾期未完成任务数
    let recentTasks: [String]
    let activeTaskSummaries: [String]
}

/// 观点摘要
struct ThoughtSummary {
    let recentThoughts: [String]
    let totalThoughts: Int
}
