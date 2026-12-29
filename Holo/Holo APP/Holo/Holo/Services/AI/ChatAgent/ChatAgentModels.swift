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

// MARK: - 6 个原子工具定义（与 HoloBackend/src/prompts/chatAgentTools.js 逐项对齐）

nonisolated enum ChatAgentToolName: String, CaseIterable, Sendable {
    case queryLifeData = "query_life_data"
    case manageTasks = "manage_tasks"
    case manageFinance = "manage_finance"
    case manageLifeRecords = "manage_life_records"
    case manageFocusAndContext = "manage_focus_and_context"
    case launchDeepAnalysis = "launch_deep_analysis"
}

nonisolated enum ChatAgentToolCatalog {
    static let allTools: [ChatAgentToolDefinition] = [
        queryLifeDataTool,
        manageTasksTool,
        manageFinanceTool,
        manageLifeRecordsTool,
        manageFocusAndContextTool,
        launchDeepAnalysisTool,
    ]

    /// Harness 2.0（P1·D5 工具清单瘦身）：纯只读/分析工具子集，剔除占 ~82% 体积的 4 个写工具 Schema
    static let readOnlyTools: [ChatAgentToolDefinition] = [
        queryLifeDataTool,
        launchDeepAnalysisTool,
    ]

    /// 估算一组工具定义序列化后的字符长度（用于 P1 A/B 瘦身实验与脱敏遥测）
    static func serializedCharacterCount(of tools: [ChatAgentToolDefinition]) -> Int {
        guard !tools.isEmpty, let data = try? JSONEncoder().encode(tools) else { return 0 }
        return data.count
    }

    private static let queryLifeDataTool = ChatAgentToolDefinition(
        name: ChatAgentToolName.queryLifeData.rawValue,
        description: "查询用户本地全模块生活数据与长期记忆：任务日程（含备注/子步骤/清单/已完成历史）、账单与预算（含明细/备注/账户余额/项目/标签与对象）、习惯打卡（含备注/完成率/历史记录）、目标进度（含描述/关联项）、想法心情（含标签与主题）、纪念日（含备注/周年数）、专注记录、健康睡眠运动身体负荷、长期记忆与过往偏好（domain=\"memory\"）、长期事情与待解事项（domain=\"matters\"）、系统日历事件（domain=\"calendar\"，只读；其中由 Holo 任务同步到「Holo」日历的镜像事件可以调整）、今日重点安排，以及跨全模块关键词检索（domain=\"all\"）。仅在用户需要了解自己的真实数据、查看或调整日历日程、或回溯过往记忆时调用；纯闲聊、情绪倾诉或通用知识问答不要调用。",
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "domain": .object([
                    "type": .string("string"),
                    "enum": .array([
                        .string("finance"), .string("tasks"), .string("habits"),
                        .string("anniversaries"), .string("thoughts"), .string("health"),
                        .string("goals"), .string("focus"), .string("memory"),
                        .string("matters"), .string("calendar"), .string("overview"), .string("all"),
                    ]),
                    "description": .string("要查询的生活领域；回溯用户长期偏好、过往观点与记忆时填 memory；查看跨天长期事情与待解事项填 matters；用户提到日历、日历上的会议/约会/日程，或要查看、调整、取消日历事件时先填 calendar（看清哪条能改、哪条只读）；按人名/事件名/关键词跨模块检索或不确定归属模块时填 all；查看今日综合安排填 overview。"),
                ]),
                "time_scope": .object([
                    "type": .string("string"),
                    "description": .string("时间范围，如 today、tomorrow、yesterday、this_week、last_week、next_week、this_month、last_month、recent_7d、recent_30d、recent_90d、recent_3m、this_year、last_year、overdue、all，具体月份 YYYY-MM（如 2026-10），具体日期 YYYY-MM-DD，或日期区间 YYYY-MM-DD..YYYY-MM-DD。"),
                ]),
                "query_mode": .object([
                    "type": .string("string"),
                    "enum": .array([.string("summary"), .string("list"), .string("budget"), .string("trend"), .string("search")]),
                    "description": .string("查询方式：summary(汇总统计)、list(明细列表)、budget(预算余量)、trend(短期对比)、search(按关键词搜索，支持匹配备注/标签/项目/子步骤)。"),
                ]),
                "keyword": .object([
                    "type": .string("string"),
                    "description": .string("可选筛选词，可匹配分类、商户、备注、财务项目、标签/对象、人名、事件名、任务/习惯/目标/想法/专注/事情关键词。"),
                ]),
                "exclude_keyword": .object([
                    "type": .string("string"),
                    "description": .string("可选排除词，用于在财务查询中剔除匹配某项目、标签、分类、商户或备注的记录（如「日本旅游」；多个词用逗号分隔）。"),
                ]),
                "item_keyword": .object([
                    "type": .string("string"),
                    "description": .string("可选商品名筛选词（购物小账场景，如「咖啡豆」「肥牛卷」「饭团」）。"),
                ]),
                "merchant": .object([
                    "type": .string("string"),
                    "description": .string("可选商家名称筛选词（购物小账场景，如「山姆」「青石街便利店」）。"),
                ]),
                "account": .object([
                    "type": .string("string"),
                    "description": .string("可选账户或账本项目筛选词（如「招商银行」「家庭账本」）。"),
                ]),
                "category": .object([
                    "type": .string("string"),
                    "description": .string("可选分类筛选词（匹配主账单分类或商品分类）。"),
                ]),
                "analysis_focus": .object([
                    "type": .string("string"),
                    "enum": .array([
                        .string("receipt_items"), .string("item_frequency"),
                        .string("item_price"), .string("item_structure"),
                        .string("item_replenishment"),
                    ]),
                    "description": .string("可选购物小账分析重点：receipt_items(单笔/跨票商品明细回查)、item_frequency(购买频率与间隔)、item_price(同款历史价格与单位价变化)、item_structure(商品消费结构与排行)、item_replenishment(补货建议，仅建议不自动建提醒)。"),
                ]),
                "compare_scope": .object([
                    "type": .string("string"),
                    "description": .string("可选对比期时间范围（用于 item_structure 对比「哪些买得比上个月勤」，如 last_month 或 YYYY-MM）。"),
                ]),
                "top_n": .object([
                    "type": .string("integer"),
                    "description": .string("可选排行数量（仅 item_structure 使用，默认 10，最大 50）。"),
                ]),
                "transaction_id": .object([
                    "type": .string("string"),
                    "description": .string("可选单笔小票或账单 ID（来自对话上下文或候选清单）；传入后精确锁定该单笔账单，绝不与其他账单合并。"),
                ]),
                "receipt_scope": .object([
                    "type": .string("string"),
                    "enum": .array([.string("single"), .string("aggregate")]),
                    "description": .string("可选小票查询粒度：用户指明「这单/那张/刚才那张」时传 single（若命中多张账单会返回候选请用户先选，不默认合并）；多单汇总时传 aggregate 或不传。"),
                ]),
            ]),
            "required": .array([.string("domain"), .string("time_scope"), .string("query_mode")]),
        ])
    )

    private static let manageTasksTool = ChatAgentToolDefinition(
        name: ChatAgentToolName.manageTasks.rawValue,
        description: "操作用户的任务与日程：新建（含强提醒、多条提前/绝对提醒、计划时间段、重复任务、子任务、标签与清单）、修改（改时间/时间段/标题/象限/提醒/强提醒/清单）、延期、标记完成或撤销完成、归档/取消归档、增删/勾选/等待子任务、管理清单、删除，以及批量调整或批量删除。客户端会自动执行三档风险门控。带计划时间段的任务会同步为「Holo」日历上的事件，改它们的计划时间段或标题就是改对应的日历事件（先用 query_life_data 的 domain=\"calendar\" 查到 holo_task_id，再用 target_task_id 精确锁定）；用户其他日历里的事件只能查看，本工具改不了，不要尝试。",
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "action": .object([
                    "type": .string("string"),
                    "enum": .array([
                        .string("create"), .string("update"), .string("complete"), .string("uncomplete"),
                        .string("postpone"), .string("archive"), .string("unarchive"), .string("delete"),
                        .string("modify_items"), .string("complete_item"), .string("wait_item"),
                        .string("manage_list"), .string("batch_update"), .string("batch_delete"),
                    ]),
                    "description": .string("操作类型。modify_items 增删子条目；complete_item 勾选或取消勾选某条子任务；wait_item 把子任务设为「先等等」或恢复；manage_list 新建/重命名/归档清单。"),
                ]),
                "title": .object(["type": .string("string"), "description": .string("新建任务时的标题，或修改后的新标题。")]),
                "target_keyword": .object(["type": .string("string"), "description": .string("定位已有任务的关键词。")]),
                "target_task_id": .object(["type": .string("string"), "description": .string("可选：精确锁定目标任务的 ID，适用于 action=update / delete。调整日历事件时传 query_life_data(domain=\"calendar\") 返回的 holo_task_id；也可传 domain=\"tasks\" 里带计划时间段任务的 task_id。传入后不再按 target_keyword 匹配。")]),
                "target_time_scope": .object(["type": .string("string"), "description": .string("定位已有任务时的原时间范围（如 today、tomorrow、last_week、overdue）。")]),
                "due_date": .object(["type": .string("string"), "description": .string("目标截止日期或时间（如 today、tomorrow 14:00、this_friday 或 YYYY-MM-DD HH:mm）。")]),
                "planned_start": .object(["type": .string("string"), "description": .string("计划开始时间（时间块起点，如 tomorrow 14:00 或 YYYY-MM-DD HH:mm）。调整日历事件的时间用本参数：只传开始时间时沿用原时长。")]),
                "planned_end": .object(["type": .string("string"), "description": .string("计划结束时间（时间块终点，须晚于开始时间且与开始同一天）。")]),
                "postpone_days": .object(["type": .string("integer"), "description": .string("仅 postpone 时可选：顺延天数。")]),
                "priority": .object(["type": .string("string"), "enum": .array([.string("low"), .string("medium"), .string("high"), .string("urgent")]), "description": .string("任务优先级。")]),
                "quadrant": .object(["type": .string("string"), "enum": .array([.string("q1"), .string("q2"), .string("q3"), .string("q4")]), "description": .string("四象限：q1重要紧急、q2重要不紧急、q3紧急不重要、q4不重要不紧急。")]),
                "enable_reminder": .object(["type": .string("boolean"), "description": .string("是否开启普通提醒。")]),
                "strong_reminder": .object(["type": .string("boolean"), "description": .string("是否开启闹钟级强提醒（iOS 26+ 生效）。")]),
                "reminder_offsets_minutes": .object(["type": .string("array"), "items": .object(["type": .string("integer")]), "description": .string("相对截止时间提前提醒的分钟数列表（如 [0, 15, 60]）。")]),
                "reminder_times": .object(["type": .string("array"), "items": .object(["type": .string("string")]), "description": .string("自定义绝对提醒时刻列表（如 [\"tomorrow 09:00\"]）。")]),
                "subtasks": .object(["type": .string("array"), "items": .object(["type": .string("string")]), "description": .string("可选子任务列表。")]),
                "list_name": .object(["type": .string("string"), "description": .string("可选清单名称（如「工作」「生活」）。")]),
                "list_action": .object(["type": .string("string"), "enum": .array([.string("create"), .string("rename"), .string("archive")]), "description": .string("仅 manage_list 时使用：新建、重命名或归档清单。")]),
                "new_list_name": .object(["type": .string("string"), "description": .string("仅 manage_list 重命名时使用：清单新名称。")]),
                "tags": .object(["type": .string("array"), "items": .object(["type": .string("string")]), "description": .string("可选任务标签列表。")]),
                "repeat_type": .object(["type": .string("string"), "enum": .array([.string("daily"), .string("weekly"), .string("monthly"), .string("yearly"), .string("weekdays"), .string("custom")]), "description": .string("重复周期：daily/weekly/monthly/yearly/weekdays/custom，非重复任务不填。")]),
                "repeat_interval": .object(["type": .string("integer"), "description": .string("重复间隔（默认 1，如每 2 天填 2）。")]),
                "repeat_weekdays": .object(["type": .string("array"), "items": .object(["type": .string("integer")]), "description": .string("每周/自定义重复的星期几数组，1=周一..7=周日（如 [1,3,5]）。")]),
                "repeat_month_day": .object(["type": .string("integer"), "description": .string("每月重复的日期（1~31）。")]),
                "add_items": .object(["type": .string("array"), "items": .object(["type": .string("string")]), "description": .string("仅 modify_items 时使用：新增子条目列表。")]),
                "remove_items": .object(["type": .string("array"), "items": .object(["type": .string("string")]), "description": .string("仅 modify_items 时使用：删除子条目列表。")]),
                "item_title": .object(["type": .string("string"), "description": .string("仅 complete_item / wait_item 时使用：子任务标题关键词。")]),
                "item_completed": .object(["type": .string("boolean"), "description": .string("仅 complete_item 时使用：true 勾选完成（默认），false 取消完成。")]),
                "wait_note": .object(["type": .string("string"), "description": .string("仅 wait_item 时使用：等待原因说明。")]),
                "wait_review_date": .object(["type": .string("string"), "description": .string("仅 wait_item 时使用：提醒回看时间。")]),
                "wait_resume": .object(["type": .string("boolean"), "description": .string("仅 wait_item 时使用：true 表示结束等待恢复子任务。")]),
                "notes": .object(["type": .string("string"), "description": .string("可选任务备注。")]),
                "confirmed": .object(["type": .string("boolean"), "description": .string("删除单条任务二次确认后传 true；创建/完成或顺延/取消补货提醒（reminder_kind=\"replenishment\"）必须在用户明确确认商品和时间后才传 true；首次删除或未确认勿传 true。")]),
                "reminder_kind": .object([
                    "type": .string("string"),
                    "enum": .array([.string("general"), .string("replenishment")]),
                    "description": .string("可选提醒类型：普通任务填 general 或不填；购物补货提醒填 replenishment（action=complete 可关闭或顺延旧提醒，客户端执行默认 09:00、拒绝过去时间、查重、防静默改期、授权与失败回滚）。"),
                ]),
                "item_name": .object(["type": .string("string"), "description": .string("仅补货提醒使用：用户明确确认要提醒补货的商品名称（如「咖啡豆」）。")]),
                "reschedule_confirmed": .object(["type": .string("boolean"), "description": .string("仅当同一商品已存在不同日期的补货提醒、且用户明确同意改期时传 true；否则严禁静默改期。")]),
                "inference_headline": .object(["type": .string("string"), "description": .string("可选（≤14字）：仅当本次归类/时间/关联确实借助了用户的个人档案、长期记忆或活跃上下文做出隐性推断时填写简短标题；常规直白记录必须留空。")]),
                "inference_reason": .object(["type": .string("string"), "description": .string("可选（≤45字）：与 inference_headline 成对填写，用一句自然中文说明依据与结论（严禁编造上下文未出现的事实）；常规直白记录必须留空。")]),
            ]),
            "required": .array([.string("action")]),
        ])
    )

    private static let manageFinanceTool = ChatAgentToolDefinition(
        name: ChatAgentToolName.manageFinance.rawValue,
        description: "操作用户的财务账单、账户、预算与项目：记支出/收入（含标签、项目、分期）、账户间转账、记退款冲抵原支出、修改或删除已有账单、设置/删除预算（周/月/年）、账户余额对账校准、管理订阅/固定支出/大件持有与使用打卡、管理专项财务项目、管理账户与收支分类。",
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "action": .object([
                    "type": .string("string"),
                    "enum": .array([
                        .string("record_expense"), .string("record_income"), .string("record_transfer"),
                        .string("record_refund"), .string("update_transaction"), .string("delete_transaction"),
                        .string("set_budget"), .string("delete_budget"), .string("reconcile_account"),
                        .string("manage_spending_project"), .string("manage_finance_project"),
                        .string("manage_account"), .string("manage_category"),
                        .string("manage_receipt_ai_preferences"),
                    ]),
                    "description": .string("财务操作类型。"),
                ]),
                "amount": .object(["type": .string("number"), "description": .string("金额（正数，默认人民币元；reconcile_account 时为账户实际余额）。")]),
                "category": .object(["type": .string("string"), "description": .string("分类名称（如餐饮、咖啡、交通、工资）。")]),
                "parent_category": .object(["type": .string("string"), "description": .string("仅 manage_category 新建二级分类时填所属一级分类名。")]),
                "category_type": .object(["type": .string("string"), "enum": .array([.string("expense"), .string("income")]), "description": .string("仅 manage_category 时使用：支出或收入分类。")]),
                "note": .object(["type": .string("string"), "description": .string("账单备注、商户名或项目说明。")]),
                "date": .object(["type": .string("string"), "description": .string("发生日期（today、yesterday 或 YYYY-MM-DD）。")]),
                "account": .object(["type": .string("string"), "description": .string("支付、收款、转出或待管理账户名。")]),
                "to_account": .object(["type": .string("string"), "description": .string("仅 record_transfer 时使用：转入目标账户名。")]),
                "transfer_fee": .object(["type": .string("number"), "description": .string("仅 record_transfer 时可选：转账手续费（元）。")]),
                "tags": .object(["type": .string("array"), "items": .object(["type": .string("string")]), "description": .string("账单标签列表。")]),
                "target_keyword": .object(["type": .string("string"), "description": .string("定位已有账单、订阅/大件、项目、账户或分类的关键词。")]),
                "target_date": .object(["type": .string("string"), "description": .string("定位原账单时的日期（today、yesterday 或 YYYY-MM-DD）。")]),
                "confirmed": .object(["type": .string("boolean"), "description": .string("仅用户明确二次确认删除已有账单/项目时传 true；首次删除勿传 true。")]),
                "budget_period": .object(["type": .string("string"), "enum": .array([.string("monthly"), .string("weekly"), .string("yearly")]), "description": .string("仅 set_budget / delete_budget 时使用：预算周期。")]),
                "project": .object(["type": .string("string"), "description": .string("可选财务项目名称。")]),
                "installment_periods": .object(["type": .string("integer"), "description": .string("分期期数（大于 1 时自动启用分期记账）。")]),
                "installment_fee_per_period": .object(["type": .string("number"), "description": .string("可选：分期每期手续费（元）。")]),
                "installment_first_due_date": .object(["type": .string("string"), "description": .string("可选：分期首期还款日（today 或 YYYY-MM-DD）。")]),
                "sub_action": .object(["type": .string("string"), "description": .string("管理类子动作：manage_spending_project(create/pause/resume/record_usage/delete)；manage_finance_project(create/complete/archive/delete)；manage_account(create/archive/unarchive/set_default/update_credit_card)；manage_category(create/rename)；manage_receipt_ai_preferences(save_alias/remove_alias/exclude_receipt/include_receipt)。")]),
                "alias_source": .object(["type": .string("string"), "description": .string("仅 manage_receipt_ai_preferences 的 save_alias/remove_alias 使用：待归并的原始商品名。")]),
                "alias_target": .object(["type": .string("string"), "description": .string("仅 manage_receipt_ai_preferences 的 save_alias 使用：用户确认归并到的标准商品名。")]),
                "transaction_id": .object(["type": .string("string"), "description": .string("仅 manage_receipt_ai_preferences 的 exclude_receipt/include_receipt 使用：要隐藏或恢复 AI 分析的小票账单 ID。")]),
                "name": .object(["type": .string("string"), "description": .string("订阅/大件、财务项目、账户或分类名称。")]),
                "new_name": .object(["type": .string("string"), "description": .string("重命名分类时的新名称。")]),
                "spending_mode": .object(["type": .string("string"), "enum": .array([.string("subscription"), .string("installment"), .string("one_off")]), "description": .string("仅 manage_spending_project 创建时使用：subscription/installment/one_off。")]),
                "frequency": .object(["type": .string("string"), "enum": .array([.string("weekly"), .string("monthly"), .string("quarterly"), .string("yearly")]), "description": .string("仅 manage_spending_project 创建订阅/分期时使用：扣款频率。")]),
                "auto_generate": .object(["type": .string("boolean"), "description": .string("仅 manage_spending_project 时可选：是否自动生成流水。")]),
                "reminder_lead_days": .object(["type": .string("integer"), "description": .string("到期提前提醒天数。")]),
                "lifespan_days": .object(["type": .string("integer"), "description": .string("仅 manage_spending_project(one_off) 时可选：预计寿命天数。")]),
                "account_type": .object(["type": .string("string"), "enum": .array([.string("cash"), .string("digital_wallet"), .string("savings"), .string("debit"), .string("credit"), .string("other")]), "description": .string("仅 manage_account 创建账户时使用：账户类型。")]),
                "credit_limit": .object(["type": .string("number"), "description": .string("仅信用卡账户可选：信用额度（元）。")]),
                "billing_day": .object(["type": .string("integer"), "description": .string("仅信用卡账户可选：每月账单日（1~31）。")]),
                "due_day": .object(["type": .string("integer"), "description": .string("仅信用卡账户可选：每月还款日（1~31）。")]),
                "inference_headline": .object(["type": .string("string"), "description": .string("可选（≤14字）：仅当本次归类/挂靠确实借助了用户的个人档案、长期记忆、活跃习惯或隐性语境时填写简短点题词；常规直白记账必须留空。")]),
                "inference_reason": .object(["type": .string("string"), "description": .string("可选（≤45字）：与 inference_headline 成对填写，一句自然中文说明为什么这样归类（只能引用上下文真实存在的事实）；常规直白记账必须留空。")]),
            ]),
            "required": .array([.string("action")]),
        ])
    )

    private static let manageLifeRecordsTool = ChatAgentToolDefinition(
        name: ChatAgentToolName.manageLifeRecords.rawValue,
        description: "管理用户的习惯、目标、想法心情与纪念日：习惯（新建/编辑/强提醒/暂停恢复/归档删除/打卡/补卡/取消打卡）、目标（新建/修改/删/重新激活/关联与解绑任务或习惯/记录量化进度/开关AI可见与主动提醒）、想法心情（新建带心情和标签/编辑/归档/删除/从想法提任务）、记录体重、纪念日（新建/修改/提醒与自动准备任务/置顶/删除/写年轮记录）。",
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "action": .object([
                    "type": .string("string"),
                    "enum": .array([
                        .string("check_in_habit"), .string("retroactive_check_in"), .string("cancel_check_in"),
                        .string("create_habit"), .string("update_habit"), .string("pause_habit"),
                        .string("resume_habit"), .string("archive_habit"), .string("delete_habit"),
                        .string("record_mood"), .string("create_note"), .string("update_note"),
                        .string("archive_note"), .string("delete_note"), .string("extract_tasks_from_note"),
                        .string("record_weight"), .string("create_anniversary"), .string("update_anniversary"),
                        .string("delete_anniversary"), .string("add_anniversary_ring"),
                        .string("create_goal"), .string("update_goal"), .string("delete_goal"),
                        .string("toggle_goal_visibility"), .string("link_task_to_goal"),
                        .string("link_habit_to_goal"), .string("unlink_from_goal"), .string("log_metric_value"),
                    ]),
                    "description": .string("记录或管理动作类型。"),
                ]),
                "title": .object(["type": .string("string"), "description": .string("习惯名、纪念日标题、目标标题或笔记标题。")]),
                "target_keyword": .object(["type": .string("string"), "description": .string("修改/暂停/归档/删除已有习惯、想法、纪念日或目标时的关键词。")]),
                "content": .object(["type": .string("string"), "description": .string("想法正文、心情说明、习惯备注、纪念日备注或年轮文字。")]),
                "value": .object(["type": .string("number"), "description": .string("习惯打卡数值、目标量化数值或体重数字（默认 kg）。")]),
                "mood": .object(["type": .string("string"), "enum": .array([.string("great"), .string("good"), .string("okay"), .string("low"), .string("stressed"), .string("tired"), .string("anxious")]), "description": .string("心情状态（record_mood 或 create_note 附带心情时使用）。")]),
                "date": .object(["type": .string("string"), "description": .string("记录、补卡或纪念日日期（today、yesterday、YYYY-MM-DD 或农历原话）。")]),
                "tags": .object(["type": .string("array"), "items": .object(["type": .string("string")]), "description": .string("想法或心情标签列表。")]),
                "frequency": .object(["type": .string("string"), "enum": .array([.string("daily"), .string("weekly"), .string("monthly")]), "description": .string("仅 create_habit / update_habit 时使用：习惯频率。")]),
                "target_count": .object(["type": .string("integer"), "description": .string("仅 create_habit / update_habit 时使用：每周或每月目标次数。")]),
                "unit": .object(["type": .string("string"), "description": .string("数值型习惯或量化目标的单位（如支、根、ml、分钟、公里、kg）。")]),
                "target_value": .object(["type": .string("number"), "description": .string("数值型习惯或量化目标的目标值。")]),
                "is_bad_habit": .object(["type": .string("boolean"), "description": .string("仅 create_habit 时可选：true 表示戒除类坏习惯。")]),
                "reminder_time": .object(["type": .string("string"), "description": .string("习惯独立提醒时间（如 08:30；填 off 或空串关闭）。")]),
                "strong_reminder": .object(["type": .string("boolean"), "description": .string("是否开启习惯闹钟级强提醒（iOS 26+）。")]),
                "pause_until": .object(["type": .string("string"), "description": .string("仅 pause_habit 时可选：暂停截止日期。")]),
                "anniversary_type": .object(["type": .string("string"), "description": .string("仅新建/修改纪念日时可选：生日、纪念日、倒数日或里程碑。")]),
                "repeat_yearly": .object(["type": .string("boolean"), "description": .string("仅纪念日操作时可选：是否每年重复。")]),
                "reminder_days_before": .object(["type": .string("integer"), "description": .string("仅纪念日操作时可选：提前几天提醒（0 表示当天）。")]),
                "generate_task": .object(["type": .string("boolean"), "description": .string("仅纪念日操作时可选：是否自动生成准备任务。")]),
                "is_pinned": .object(["type": .string("boolean"), "description": .string("仅纪念日操作时可选：是否置顶展示。")]),
                "enable": .object(["type": .string("boolean"), "description": .string("开关参数：目标 AI 可见性或纪念日提醒开关。")]),
                "goal_title": .object(["type": .string("string"), "description": .string("目标名称关键词。")]),
                "goal_kind": .object(["type": .string("string"), "enum": .array([.string("process"), .string("cumulative"), .string("target"), .string("maintain")]), "description": .string("仅 create_goal 时可选：过程/累积/达标/保持型。")]),
                "goal_domain": .object(["type": .string("string"), "enum": .array([.string("study"), .string("health"), .string("career"), .string("finance"), .string("life"), .string("project"), .string("other")]), "description": .string("仅 create_goal 时可选：目标领域。")]),
                "deadline": .object(["type": .string("string"), "description": .string("仅 create_goal 时可选：目标截止日期。")]),
                "goal_field": .object(["type": .string("string"), "enum": .array([.string("title"), .string("deadline"), .string("summary"), .string("desiredOutcome"), .string("motivation"), .string("status"), .string("proactiveNudge")]), "description": .string("仅 update_goal 时使用：要修改的目标字段。")]),
                "goal_value": .object(["type": .string("string"), "description": .string("仅 update_goal 时使用：修改后的新值。")]),
                "target_title": .object(["type": .string("string"), "description": .string("关联/解绑目标或记录数值时的任务标题或习惯名称。")]),
                "confirmed": .object(["type": .string("boolean"), "description": .string("仅二次确认删除习惯/目标/想法/纪念日时传 true；首次删除勿传 true。")]),
                "inference_headline": .object(["type": .string("string"), "description": .string("可选（≤14字）：仅当本次习惯打卡/生活记录确实借助了个人档案、长期记忆或隐性映射时填写；常规直白记录必须留空。")]),
                "inference_reason": .object(["type": .string("string"), "description": .string("可选（≤45字）：与 inference_headline 成对填写，一句自然中文说明推断依据（严禁编造未出现的事实）；常规直白记录必须留空。")]),
            ]),
            "required": .array([.string("action")]),
        ])
    )

    private static let manageFocusAndContextTool = ChatAgentToolDefinition(
        name: ChatAgentToolName.manageFocusAndContext.rawValue,
        description: "控制专注番茄钟（开始/暂停/继续/放弃/进入休息/结束/删除专注记录）、治理长期记忆（确认/纠偏改写/标为过时/标为不准确/停用/彻底遗忘/恢复），以及管理跨天长期「事情（Matter）」（新建/完成/归档/重开/把待解事项一键转成任务）。",
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "action": .object([
                    "type": .string("string"),
                    "enum": .array([
                        .string("start_focus"), .string("pause_focus"), .string("resume_focus"),
                        .string("give_up_focus"), .string("begin_rest"), .string("finish_focus"),
                        .string("delete_focus_session"),
                        .string("confirm_memory"), .string("correct_memory"), .string("mark_memory_outdated"),
                        .string("mark_memory_inaccurate"), .string("disable_memory"), .string("forget_memory"),
                        .string("restore_memory"),
                        .string("create_matter"), .string("complete_matter"), .string("archive_matter"),
                        .string("reopen_matter"), .string("convert_open_loop_to_task"),
                    ]),
                    "description": .string("专注控制、长期记忆治理或事情管理动作。"),
                ]),
                "duration_minutes": .object(["type": .string("integer"), "description": .string("仅 start_focus 时可选：专注时长（分钟，默认 25）。")]),
                "rest_minutes": .object(["type": .string("integer"), "description": .string("仅 start_focus 时可选：休息时长（分钟，默认 5）。")]),
                "focus_theme": .object(["type": .string("string"), "enum": .array([.string("incense"), .string("moonPhase"), .string("inkWash"), .string("tide"), .string("growthRing")]), "description": .string("仅 start_focus 时可选：纸本动效主题。")]),
                "binding_type": .object(["type": .string("string"), "enum": .array([.string("none"), .string("task"), .string("habit")]), "description": .string("仅 start_focus 时可选：自由专注、绑定任务或绑定习惯。")]),
                "target_keyword": .object(["type": .string("string"), "description": .string("定位绑定任务/习惯、长期记忆或「事情」的关键词。")]),
                "title": .object(["type": .string("string"), "description": .string("新建「事情」标题，或 convert_open_loop_to_task 的待解事项关键词。")]),
                "content": .object(["type": .string("string"), "description": .string("correct_memory 新陈述 / create_matter 目标日期 / convert_open_loop_to_task 待解事项关键词。")]),
                "confirmed": .object(["type": .string("boolean"), "description": .string("仅二次确认删除专注记录或彻底遗忘记忆时传 true。")]),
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
                    "description": .string("深度分析类型：deep_analysis/weekly_plan/period_replay。"),
                ]),
                "question": .object(["type": .string("string"), "description": .string("提炼后的分析目标问题。")]),
                "explicit_request": .object(["type": .string("boolean"), "description": .string("用户原话是否明确要求深度分析/周报/复盘，模糊提问填 false。")]),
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
        // 整个分片恰好是标签开头（如分片就是 `<thi`）也要暂存：从 maxLen 起判，不能漏掉整片
        for len in stride(from: maxLen, through: 1, by: -1) {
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
