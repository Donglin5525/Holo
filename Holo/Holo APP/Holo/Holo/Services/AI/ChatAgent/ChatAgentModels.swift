//
//  ChatAgentModels.swift
//  Holo
//
//  Holo 1.2.3+ 原生 Tool Calling 自由对话双轨新通道（purpose: "chat_agent"）数据契约与流式分片拼接器。
//  单一真源：HoloBackend/src/prompts/chatAgentTools.js & HoloBackend/src/app.js
//

import Foundation

// MARK: - OpenAI-Compatible Tool Calling Wire Models

nonisolated struct ChatAgentToolCallFunction: Codable, Equatable, Sendable {
    let name: String
    let arguments: String
}

nonisolated struct ChatAgentToolCall: Codable, Equatable, Sendable {
    let id: String
    let type: String
    let function: ChatAgentToolCallFunction

    init(id: String, type: String = "function", name: String, arguments: String) {
        self.id = id
        self.type = type
        self.function = ChatAgentToolCallFunction(name: name, arguments: arguments)
    }
}

/// 专用于 `purpose: "chat_agent"` 的多轮对话消息契约：
/// - `assistant` 发起工具调用时允许 `content: nil` + 非空 `tool_calls`
/// - `tool` 回传结果时必须携带 `tool_call_id` 与字符串 `content`
nonisolated struct ChatAgentMessageDTO: Encodable, Equatable, Sendable {
    let role: String
    let content: String?
    let toolCalls: [ChatAgentToolCall]?
    let toolCallId: String?

    enum CodingKeys: String, CodingKey {
        case role, content
        case toolCalls = "tool_calls"
        case toolCallId = "tool_call_id"
    }

    static func system(_ content: String) -> ChatAgentMessageDTO {
        ChatAgentMessageDTO(role: "system", content: content, toolCalls: nil, toolCallId: nil)
    }

    static func user(_ content: String) -> ChatAgentMessageDTO {
        ChatAgentMessageDTO(role: "user", content: content, toolCalls: nil, toolCallId: nil)
    }

    static func assistant(_ content: String) -> ChatAgentMessageDTO {
        ChatAgentMessageDTO(role: "assistant", content: content, toolCalls: nil, toolCallId: nil)
    }

    static func assistantToolCalls(_ toolCalls: [ChatAgentToolCall], content: String? = nil) -> ChatAgentMessageDTO {
        ChatAgentMessageDTO(role: "assistant", content: content, toolCalls: toolCalls, toolCallId: nil)
    }

    static func toolResult(toolCallId: String, content: String) -> ChatAgentMessageDTO {
        ChatAgentMessageDTO(role: "tool", content: content, toolCalls: nil, toolCallId: toolCallId)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(role, forKey: .role)
        if let toolCalls, !toolCalls.isEmpty {
            // OpenAI 协议约定：assistant 发起 tool_calls 且无正文时显式编码 content: null
            if let content {
                try container.encode(content, forKey: .content)
            } else {
                try container.encodeNil(forKey: .content)
            }
            try container.encode(toolCalls, forKey: .toolCalls)
        } else {
            try container.encode(content ?? "", forKey: .content)
        }
        try container.encodeIfPresent(toolCallId, forKey: .toolCallId)
    }
}

/// 任意 JSON 值（用于扁平工具 Schema 编码，避免强依赖第三方 JSON 库）
nonisolated enum ChatAgentJSONValue: Encodable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([ChatAgentJSONValue])
    case object([String: ChatAgentJSONValue])

    func encode(to encoder: Encoder) throws {
        switch self {
        case .string(let v):
            var c = encoder.singleValueContainer()
            try c.encode(v)
        case .number(let v):
            var c = encoder.singleValueContainer()
            try c.encode(v)
        case .bool(let v):
            var c = encoder.singleValueContainer()
            try c.encode(v)
        case .array(let arr):
            var c = encoder.unkeyedContainer()
            for item in arr { try c.encode(item) }
        case .object(let dict):
            var c = encoder.container(keyedBy: DynamicCodingKey.self)
            for (k, v) in dict.sorted(by: { $0.key < $1.key }) {
                try c.encode(v, forKey: DynamicCodingKey(stringValue: k))
            }
        }
    }

    private struct DynamicCodingKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
}

nonisolated struct ChatAgentToolFunctionSchema: Encodable, Equatable, Sendable {
    let name: String
    let description: String
    let parameters: ChatAgentJSONValue
}

nonisolated struct ChatAgentToolDefinition: Encodable, Equatable, Sendable {
    let type: String
    let function: ChatAgentToolFunctionSchema

    init(name: String, description: String, parameters: ChatAgentJSONValue) {
        self.type = "function"
        self.function = ChatAgentToolFunctionSchema(
            name: name,
            description: description,
            parameters: parameters
        )
    }
}

nonisolated struct ChatAgentCompletionRequest: Encodable, Sendable {
    let purpose: String
    let messages: [ChatAgentMessageDTO]
    let stream: Bool
    let tools: [ChatAgentToolDefinition]
    let toolChoice: String
    let parallelToolCalls: Bool
    let usageActionId: String
    let profileBrief: String?

    enum CodingKeys: String, CodingKey {
        case purpose, messages, stream, tools, usageActionId, profileBrief
        case toolChoice = "tool_choice"
        case parallelToolCalls = "parallel_tool_calls"
    }

    init(
        messages: [ChatAgentMessageDTO],
        stream: Bool = true,
        tools: [ChatAgentToolDefinition] = ChatAgentToolCatalog.allTools,
        toolChoice: String = "auto",
        parallelToolCalls: Bool = true,
        usageActionId: String,
        profileBrief: String? = nil
    ) {
        self.purpose = HoloBackendPurpose.chatAgent.rawValue
        self.messages = messages
        self.stream = stream
        self.tools = tools
        self.toolChoice = toolChoice
        self.parallelToolCalls = parallelToolCalls
        self.usageActionId = usageActionId
        self.profileBrief = profileBrief
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(purpose, forKey: .purpose)
        try container.encode(messages, forKey: .messages)
        try container.encode(stream, forKey: .stream)
        try container.encode(tools, forKey: .tools)
        try container.encode(toolChoice, forKey: .toolChoice)
        try container.encode(parallelToolCalls, forKey: .parallelToolCalls)
        try container.encode(usageActionId, forKey: .usageActionId)
        if let profileBrief, !profileBrief.isEmpty {
            try container.encode(profileBrief, forKey: .profileBrief)
        }
    }
}

// MARK: - 5 个原子工具定义（与 HoloBackend/src/prompts/chatAgentTools.js 逐项对齐）

nonisolated enum ChatAgentToolName: String, CaseIterable, Sendable {
    case queryLifeData = "query_life_data"
    case manageTasks = "manage_tasks"
    case manageFinance = "manage_finance"
    case manageLifeRecords = "manage_life_records"
    case launchDeepAnalysis = "launch_deep_analysis"
}

nonisolated enum ChatAgentToolCatalog {
    static let allTools: [ChatAgentToolDefinition] = [
        queryLifeDataTool,
        manageTasksTool,
        manageFinanceTool,
        manageLifeRecordsTool,
        launchDeepAnalysisTool,
    ]

    private static let queryLifeDataTool = ChatAgentToolDefinition(
        name: ChatAgentToolName.queryLifeData.rawValue,
        description: "查询用户本地全模块生活数据与长期记忆：任务日程（含备注/子步骤/清单/已完成历史）、账单与预算（含明细/备注/账户余额/项目/标签与对象）、习惯打卡（含备注/完成率/历史记录）、目标进度（含描述/关联项）、想法心情（含标签与主题）、纪念日（含备注/周年数）、专注记录、健康睡眠运动身体负荷、长期记忆与过往偏好（domain=\"memory\"）、今日重点安排，以及跨全模块关键词检索（domain=\"all\"）。仅在用户需要了解自己的真实数据或回溯过往记忆时调用；纯闲聊、情绪倾诉或通用知识问答不要调用。",
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "domain": .object([
                    "type": .string("string"),
                    "enum": .array([
                        .string("finance"), .string("tasks"), .string("habits"),
                        .string("anniversaries"), .string("thoughts"), .string("health"),
                        .string("goals"), .string("focus"), .string("memory"),
                        .string("overview"), .string("all"),
                    ]),
                    "description": .string("要查询的生活领域；回溯用户长期偏好、过往观点与记忆时填 memory；按人名/事件名/关键词跨模块检索或不确定归属模块时填 all；查看今日综合安排填 overview。"),
                ]),
                "time_scope": .object([
                    "type": .string("string"),
                    "description": .string("时间范围，如 today、tomorrow、yesterday、this_week、last_week、next_week、this_month、last_month、recent_7d、recent_30d、this_year、last_year、overdue、all，具体月份 YYYY-MM（如 2026-10），具体日期 YYYY-MM-DD，或日期区间 YYYY-MM-DD..YYYY-MM-DD。"),
                ]),
                "query_mode": .object([
                    "type": .string("string"),
                    "enum": .array([.string("summary"), .string("list"), .string("budget"), .string("trend"), .string("search")]),
                    "description": .string("查询方式：summary(汇总统计)、list(明细列表)、budget(预算余量)、trend(短期对比)、search(按关键词搜索，支持匹配备注/标签/项目/子步骤)。"),
                ]),
                "keyword": .object([
                    "type": .string("string"),
                    "description": .string("可选筛选词，可匹配分类、商户、备注、财务项目、标签/对象、人名、事件名、任务/习惯/目标/想法/专注关键词。"),
                ]),
                "exclude_keyword": .object([
                    "type": .string("string"),
                    "description": .string("可选排除词，用于在财务查询中剔除匹配某项目、标签、分类、商户或备注的记录（如「日本旅游」；多个词用逗号分隔）。"),
                ]),
            ]),
            "required": .array([.string("domain"), .string("time_scope"), .string("query_mode")]),
        ])
    )

    private static let manageTasksTool = ChatAgentToolDefinition(
        name: ChatAgentToolName.manageTasks.rawValue,
        description: "操作用户的任务与日程：新建（含重复任务、子任务与清单）、修改（改时间/标题/象限/提醒）、增删已有清单条目、标记完成、删除，以及批量调整或批量删除。客户端会自动执行三档风险门控。",
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "action": .object([
                    "type": .string("string"),
                    "enum": .array([.string("create"), .string("update"), .string("complete"), .string("delete"), .string("modify_items"), .string("batch_update"), .string("batch_delete")]),
                    "description": .string("操作类型。modify_items 用于给已有清单/待办增删子条目。"),
                ]),
                "title": .object(["type": .string("string"), "description": .string("新建任务时的标题，或修改后的新标题。")]),
                "target_keyword": .object(["type": .string("string"), "description": .string("修改/完成/删除/增删条目时用于定位已有任务的关键词。")]),
                "target_time_scope": .object(["type": .string("string"), "description": .string("定位已有任务时的原时间范围（如 today、tomorrow、last_week、overdue）。")]),
                "due_date": .object(["type": .string("string"), "description": .string("目标截止日期或时间。")]),
                "priority": .object(["type": .string("string"), "enum": .array([.string("low"), .string("medium"), .string("high"), .string("urgent")])]),
                "quadrant": .object(["type": .string("string"), "enum": .array([.string("q1"), .string("q2"), .string("q3"), .string("q4")])]),
                "enable_reminder": .object(["type": .string("boolean")]),
                "subtasks": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
                "list_name": .object(["type": .string("string")]),
                "repeat_type": .object(["type": .string("string"), "enum": .array([.string("daily"), .string("weekly"), .string("monthly"), .string("yearly"), .string("weekdays"), .string("custom")])]),
                "repeat_interval": .object(["type": .string("integer")]),
                "repeat_weekdays": .object(["type": .string("array"), "items": .object(["type": .string("integer")])]),
                "repeat_month_day": .object(["type": .string("integer")]),
                "add_items": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
                "remove_items": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
                "notes": .object(["type": .string("string")]),
            ]),
            "required": .array([.string("action")]),
        ])
    )

    private static let manageFinanceTool = ChatAgentToolDefinition(
        name: ChatAgentToolName.manageFinance.rawValue,
        description: "操作用户的财务账单与预算：记支出、记收入、账户间转账、修改或删除已有账单、设置预算。支持挂靠财务项目与分期付款。",
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "action": .object([
                    "type": .string("string"),
                    "enum": .array([.string("record_expense"), .string("record_income"), .string("record_transfer"), .string("update_transaction"), .string("delete_transaction"), .string("set_budget")]),
                ]),
                "amount": .object(["type": .string("number"), "description": .string("金额（正数，默认人民币元）。")]),
                "category": .object(["type": .string("string")]),
                "note": .object(["type": .string("string")]),
                "date": .object(["type": .string("string")]),
                "account": .object(["type": .string("string")]),
                "to_account": .object(["type": .string("string")]),
                "target_keyword": .object(["type": .string("string")]),
                "target_date": .object(["type": .string("string")]),
                "budget_period": .object(["type": .string("string"), "enum": .array([.string("monthly"), .string("weekly")])]),
                "project": .object(["type": .string("string")]),
                "installment_periods": .object(["type": .string("integer")]),
                "installment_fee_per_period": .object(["type": .string("number")]),
                "installment_first_due_date": .object(["type": .string("string")]),
            ]),
            "required": .array([.string("action")]),
        ])
    )

    private static let manageLifeRecordsTool = ChatAgentToolDefinition(
        name: ChatAgentToolName.manageLifeRecords.rawValue,
        description: "记录用户的日常轻数据与管理目标：习惯打卡、记录心情、记录想法/笔记、记录体重、新建或修改纪念日、修改目标字段/状态、将任务或习惯关联到目标、记录目标或习惯的量化数值。",
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "action": .object([
                    "type": .string("string"),
                    "enum": .array([
                        .string("check_in_habit"), .string("record_mood"), .string("create_note"),
                        .string("record_weight"), .string("create_anniversary"), .string("update_anniversary"),
                        .string("update_goal"), .string("toggle_goal_visibility"), .string("link_task_to_goal"), .string("link_habit_to_goal"),
                        .string("log_metric_value"),
                    ]),
                ]),
                "title": .object(["type": .string("string")]),
                "content": .object(["type": .string("string")]),
                "value": .object(["type": .string("number")]),
                "mood": .object(["type": .string("string"), "enum": .array([.string("great"), .string("good"), .string("okay"), .string("low"), .string("stressed"), .string("tired"), .string("anxious")])]),
                "date": .object(["type": .string("string")]),
                "tags": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
                "anniversary_type": .object(["type": .string("string")]),
                "repeat_yearly": .object(["type": .string("boolean")]),
                "enable": .object(["type": .string("boolean")]),
                "goal_title": .object(["type": .string("string")]),
                "goal_field": .object(["type": .string("string"), "enum": .array([.string("title"), .string("deadline"), .string("summary"), .string("desiredOutcome"), .string("motivation"), .string("status")])]),
                "goal_value": .object(["type": .string("string")]),
                "target_title": .object(["type": .string("string")]),
            ]),
            "required": .array([.string("action")]),
        ])
    )

    private static let launchDeepAnalysisTool = ChatAgentToolDefinition(
        name: ChatAgentToolName.launchDeepAnalysis.rawValue,
        description: "发起重型云端异步深度分析或周期生活规划（耗时较长、消耗较高额度）。仅用于跨多模块关联分析、长周期趋势诊断或周/月度生活规划；常规查询优先用 query_life_data。",
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "analysis_type": .object([
                    "type": .string("string"),
                    "enum": .array([.string("deep_analysis"), .string("weekly_plan"), .string("period_replay")]),
                ]),
                "question": .object(["type": .string("string")]),
                "explicit_request": .object(["type": .string("boolean")]),
            ]),
            "required": .array([.string("analysis_type"), .string("question"), .string("explicit_request")]),
        ])
    )
}

// MARK: - SSE 流式 Tool Call 分片解码与聚合器

nonisolated struct ChatAgentSSEChunk: Decodable, Sendable {
    struct SSEChoice: Decodable, Sendable {
        struct SSEDelta: Decodable, Sendable {
            struct ToolCallDelta: Decodable, Sendable {
                struct FunctionDelta: Decodable, Sendable {
                    let name: String?
                    let arguments: String?
                }
                let index: Int?
                let id: String?
                let type: String?
                let function: FunctionDelta?
            }
            let content: String?
            let toolCalls: [ToolCallDelta]?

            enum CodingKeys: String, CodingKey {
                case content
                case toolCalls = "tool_calls"
            }
        }
        let delta: SSEDelta?
        let finishReason: String?

        enum CodingKeys: String, CodingKey {
            case delta
            case finishReason = "finish_reason"
        }
    }
    let choices: [SSEChoice]?
}

nonisolated struct ChatAgentRoundOutcome: Equatable, Sendable {
    let textContent: String
    let toolCalls: [ChatAgentToolCall]
    let finishReason: String?
}

/// 将单轮 SSE 流逐行解析：
/// - 文本分片实时产出（供 UI 流式渲染），并自动剥离 Qwen 等推理模型偶发泄漏的 `<think>...</think>` / `</think>` 标签
/// - `delta.tool_calls` 按 `index` 精准拼接 `id` / `name` / `arguments`
nonisolated struct ChatAgentSSEAccumulator: Sendable {
    private struct PartialToolCall: Sendable {
        var id: String = ""
        var type: String = "function"
        var name: String = ""
        var arguments: String = ""
    }

    private var textParts: [String] = []
    private var partials: [Int: PartialToolCall] = [:]
    private(set) var finishReason: String?

    // 流式思考标签过滤器状态（处理跨 SSE 分片拆开的 `<think>` / `</think>`）
    private var insideThinkBlock: Bool = false
    private var pendingTagBuffer: String = ""
    private var hasEmittedVisibleText: Bool = false

    /// 解析单行 SSE 文本；若包含正文增量则返回增量文本，否则返回 nil
    mutating func consume(line: String) -> String? {
        guard !line.isEmpty, !line.hasPrefix(":") else { return nil }
        let payloadSubstring: Substring
        if line.hasPrefix("data: ") {
            payloadSubstring = line.dropFirst(6)
        } else if line.hasPrefix("data:") {
            payloadSubstring = line.dropFirst(5)
        } else {
            return nil
        }

        let trimmed = payloadSubstring.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "[DONE]" else { return nil }
        guard let data = trimmed.data(using: .utf8),
              let chunk = try? JSONDecoder().decode(ChatAgentSSEChunk.self, from: data),
              let choice = chunk.choices?.first else {
            return nil
        }

        if let reason = choice.finishReason, !reason.isEmpty {
            finishReason = reason
        }

        if let toolDeltas = choice.delta?.toolCalls {
            for item in toolDeltas {
                let idx = item.index ?? partials.count
                var entry = partials[idx] ?? PartialToolCall()
                if let id = item.id, !id.isEmpty { entry.id = id }
                if let type = item.type, !type.isEmpty { entry.type = type }
                if let name = item.function?.name { entry.name += name }
                if let args = item.function?.arguments { entry.arguments += args }
                partials[idx] = entry
            }
        }

        if let rawContent = choice.delta?.content, !rawContent.isEmpty {
            let clean = filterThinkTags(rawContent)
            if !clean.isEmpty {
                textParts.append(clean)
                return clean
            }
        }
        return nil
    }

    mutating func finalize() -> ChatAgentRoundOutcome {
        // 冲刷残留的非标签缓冲区
        if !insideThinkBlock, !pendingTagBuffer.isEmpty {
            let tail = Self.stripResidualThinkMarkers(pendingTagBuffer)
            pendingTagBuffer = ""
            if !tail.isEmpty {
                let trimmedTail = hasEmittedVisibleText
                    ? tail
                    : String(tail.drop(while: { $0.isWhitespace || $0.isNewline }))
                if !trimmedTail.isEmpty {
                    textParts.append(trimmedTail)
                    hasEmittedVisibleText = true
                }
            }
        }
        let sortedCalls = partials
            .sorted(by: { $0.key < $1.key })
            .map { _, entry in
                ChatAgentToolCall(
                    id: entry.id.isEmpty ? UUID().uuidString : entry.id,
                    type: entry.type,
                    name: entry.name,
                    arguments: entry.arguments
                )
            }
        return ChatAgentRoundOutcome(
            textContent: textParts.joined(),
            toolCalls: sortedCalls,
            finishReason: finishReason
        )
    }

    private mutating func filterThinkTags(_ chunk: String) -> String {
        var input = pendingTagBuffer + chunk
        pendingTagBuffer = ""
        var output = ""

        while !input.isEmpty {
            if insideThinkBlock {
                if let closeRange = input.range(of: "</think>", options: .caseInsensitive) {
                    insideThinkBlock = false
                    input = String(input[closeRange.upperBound...])
                    continue
                }
                // 保留末尾可能是不完整的 `</think>` 前缀，丢弃其余思考文本
                pendingTagBuffer = Self.trailingTagPrefix(in: input, targets: ["</think>"])
                break
            } else {
                let openRange = input.range(of: "<think>", options: .caseInsensitive)
                let strayCloseRange = input.range(of: "</think>", options: .caseInsensitive)

                if let openRange, strayCloseRange == nil || openRange.lowerBound < strayCloseRange!.lowerBound {
                    output += String(input[..<openRange.lowerBound])
                    insideThinkBlock = true
                    input = String(input[openRange.upperBound...])
                    continue
                }
                if let strayCloseRange {
                    // Qwen3.7-flash 实锤：reasoning_content 结束后偶发在 content 开头吐一个孤立 `</think>`
                    output += String(input[..<strayCloseRange.lowerBound])
                    input = String(input[strayCloseRange.upperBound...])
                    continue
                }

                let partialPrefix = Self.trailingTagPrefix(in: input, targets: ["<think>", "</think>"])
                if !partialPrefix.isEmpty {
                    let safeEnd = input.index(input.endIndex, offsetBy: -partialPrefix.count)
                    output += String(input[..<safeEnd])
                    pendingTagBuffer = partialPrefix
                } else {
                    output += input
                }
                break
            }
        }

        if !hasEmittedVisibleText {
            let trimmed = String(output.drop(while: { $0.isWhitespace || $0.isNewline }))
            if !trimmed.isEmpty {
                hasEmittedVisibleText = true
            }
            return trimmed
        }
        return output
    }

    private static func trailingTagPrefix(in text: String, targets: [String]) -> String {
        let lower = text.lowercased()
        let maxLen = min(text.count, targets.map(\.count).max() ?? 8)
        guard maxLen > 0 else { return "" }
        for len in stride(from: maxLen - 1, through: 1, by: -1) {
            let suffix = String(lower.suffix(len))
            if targets.contains(where: { $0.hasPrefix(suffix) }) {
                return String(text.suffix(len))
            }
        }
        return ""
    }

    private static func stripResidualThinkMarkers(_ text: String) -> String {
        text
            .replacingOccurrences(of: "<think>", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "</think>", with: "", options: .caseInsensitive)
    }
}
