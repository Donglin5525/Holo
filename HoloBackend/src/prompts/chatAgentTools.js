/**
 * Holo 1.2.3+ 原生 Tool Calling 自由对话（purpose: "chat_agent"）原子工具真源。
 *
 * 设计纪律：
 * 1. 仅保留 5 个正交、扁平参数的原子工具，避免重演 27 选 1 膨胀，最大化 Flash 级模型的工具调用精准率。
 * 2. 确定性规则（日期换算、历史截断、退款净额、分类匹配、三档风险门控、撤销快照）全由客户端本地执行器兜底；
 *    模型只传自然语义参数，不自己算日期和金额。
 * 3. 客户端 M2 接入时以此文件为唯一契约参考，并配套建立跨端契约测试。
 */

export const CHAT_AGENT_TOOL_NAMES = Object.freeze([
  "query_life_data",
  "manage_tasks",
  "manage_finance",
  "manage_life_records",
  "launch_deep_analysis",
]);

export const CHAT_AGENT_TOOLS = Object.freeze([
  {
    type: "function",
    function: {
      name: "query_life_data",
      description:
        "查询用户本地全模块生活数据与长期记忆：任务日程（含备注/子步骤/清单/已完成历史）、账单与预算（含明细/备注/账户余额/项目/标签与对象）、习惯打卡（含备注/完成率/历史记录）、目标进度（含描述/关联项）、想法心情（含标签与主题）、纪念日（含备注/周年数）、专注记录、健康睡眠运动身体负荷、长期记忆与过往偏好（domain=\"memory\"）、今日重点安排，以及跨全模块关键词检索（domain=\"all\"）。仅在用户需要了解自己的真实数据或回溯过往记忆时调用；纯闲聊、情绪倾诉或通用知识问答不要调用。",
      parameters: {
        type: "object",
        properties: {
          domain: {
            type: "string",
            enum: [
              "finance",
              "tasks",
              "habits",
              "anniversaries",
              "thoughts",
              "health",
              "goals",
              "focus",
              "memory",
              "overview",
              "all",
            ],
            description:
              "要查询的生活领域；回溯用户长期偏好、过往观点与记忆时填 memory；按人名/事件名/关键词跨模块检索或不确定归属模块时填 all；查看今日综合安排填 overview。",
          },
          time_scope: {
            type: "string",
            description:
              "时间范围，如 today、tomorrow、yesterday、this_week、last_week、next_week、this_month、last_month、recent_7d、recent_30d、this_year、last_year、overdue、all，具体月份 YYYY-MM（如 2026-10），具体日期 YYYY-MM-DD，或日期区间 YYYY-MM-DD..YYYY-MM-DD。",
          },
          query_mode: {
            type: "string",
            enum: ["summary", "list", "budget", "trend", "search"],
            description:
              "查询方式：summary(汇总统计)、list(明细列表)、budget(预算余量)、trend(短期对比)、search(按关键词搜索，支持匹配备注/标签/项目/子步骤)。",
          },
          keyword: {
            type: "string",
            description:
              "可选筛选词，可匹配分类、商户、备注、财务项目、标签/对象、人名、事件名、任务/习惯/目标/想法/专注关键词。",
          },
          exclude_keyword: {
            type: "string",
            description:
              "可选排除词，用于在财务查询中剔除匹配某项目、标签、分类、商户或备注的记录（如「日本旅游」；多个词用逗号分隔）。",
          },
        },
        required: ["domain", "time_scope", "query_mode"],
      },
    },
  },
  {
    type: "function",
    function: {
      name: "manage_tasks",
      description:
        "操作用户的任务与日程：新建、修改（改时间/标题/象限/提醒/子任务）、标记完成、删除，以及批量调整或批量删除。客户端会自动执行三档风险门控（单条轻改绿灯+撤销，批量/歧义出勾选预览，删除出红灯确认）。",
      parameters: {
        type: "object",
        properties: {
          action: {
            type: "string",
            enum: [
              "create",
              "update",
              "complete",
              "delete",
              "batch_update",
              "batch_delete",
            ],
            description: "操作类型。",
          },
          title: {
            type: "string",
            description: "新建任务时的标题，或修改后的新标题。",
          },
          target_keyword: {
            type: "string",
            description: "修改/完成/删除时用于定位已有任务的关键词（如会议名、事项名）。",
          },
          target_time_scope: {
            type: "string",
            description: "定位已有任务时的原时间范围（如 today、tomorrow、last_week、overdue）。",
          },
          due_date: {
            type: "string",
            description: "目标截止日期或时间（如 tomorrow 14:00、this_friday、next_monday、或 YYYY-MM-DD HH:mm）。",
          },
          priority: {
            type: "string",
            enum: ["low", "medium", "high", "urgent"],
            description: "任务优先级。",
          },
          quadrant: {
            type: "string",
            enum: ["q1", "q2", "q3", "q4"],
            description: "四象限：q1重要紧急、q2重要不紧急、q3紧急不重要、q4不重要不紧急。",
          },
          enable_reminder: {
            type: "boolean",
            description: "是否开启提醒。",
          },
          subtasks: {
            type: "array",
            items: { type: "string" },
            description: "可选子任务列表。",
          },
          notes: {
            type: "string",
            description: "可选任务备注。",
          },
        },
        required: ["action"],
      },
    },
  },
  {
    type: "function",
    function: {
      name: "manage_finance",
      description:
        "操作用户的财务账单与预算：记支出、记收入、账户间转账、修改或删除已有账单、设置预算。客户端负责分类匹配、三档风险门控与撤销。",
      parameters: {
        type: "object",
        properties: {
          action: {
            type: "string",
            enum: [
              "record_expense",
              "record_income",
              "record_transfer",
              "update_transaction",
              "delete_transaction",
              "set_budget",
            ],
            description: "财务操作类型。",
          },
          amount: {
            type: "number",
            description: "金额（正数，单位默认人民币元）。",
          },
          category: {
            type: "string",
            description: "分类名称（如餐饮、咖啡、交通、购物、工资等）。",
          },
          note: {
            type: "string",
            description: "账单备注或商户名称。",
          },
          date: {
            type: "string",
            description: "账单发生日期（today、yesterday 或 YYYY-MM-DD）。",
          },
          account: {
            type: "string",
            description: "支付或收款账户名（如微信、支付宝、招商银行）。",
          },
          to_account: {
            type: "string",
            description: "仅 record_transfer 时使用，转入目标账户名。",
          },
          target_keyword: {
            type: "string",
            description: "修改或删除已有账单时的定位关键词（如吃饭、打车、咖啡）。",
          },
          target_date: {
            type: "string",
            description: "修改或删除已有账单时的原日期范围（如 today、yesterday）。",
          },
          budget_period: {
            type: "string",
            enum: ["monthly", "weekly"],
            description: "仅 set_budget 时使用，预算周期。",
          },
        },
        required: ["action"],
      },
    },
  },
  {
    type: "function",
    function: {
      name: "manage_life_records",
      description:
        "记录用户的日常轻数据：习惯打卡、记录心情、记录想法/笔记、记录体重、新建或修改纪念日。",
      parameters: {
        type: "object",
        properties: {
          action: {
            type: "string",
            enum: [
              "check_in_habit",
              "record_mood",
              "create_note",
              "record_weight",
              "create_anniversary",
              "update_anniversary",
            ],
            description: "记录动作类型。",
          },
          title: {
            type: "string",
            description: "习惯名、纪念日标题或笔记标题。",
          },
          content: {
            type: "string",
            description: "想法正文或心情说明。",
          },
          value: {
            type: "number",
            description: "习惯数值或体重数字（kg）。",
          },
          mood: {
            type: "string",
            enum: ["great", "good", "okay", "low", "stressed", "tired", "anxious"],
            description: "心情状态（仅 record_mood 时使用）。",
          },
          date: {
            type: "string",
            description: "记录或纪念日日期（today 或 YYYY-MM-DD）。",
          },
        },
        required: ["action"],
      },
    },
  },
  {
    type: "function",
    function: {
      name: "launch_deep_analysis",
      description:
        "发起重型云端异步深度分析或周期生活规划（耗时较长、消耗较高额度）。仅用于跨多模块关联分析、长周期趋势诊断或周/月度生活规划；常规单月/单周开销或任务查询请优先用 query_life_data，不要滥用本工具。",
      parameters: {
        type: "object",
        properties: {
          analysis_type: {
            type: "string",
            enum: ["deep_analysis", "weekly_plan", "period_replay"],
            description: "深度分析类型。",
          },
          question: {
            type: "string",
            description: "提炼后的分析目标问题。",
          },
          explicit_request: {
            type: "boolean",
            description:
              "用户原话是否明确要求做深度分析/出周报/生成复盘报告。模糊提问填 false，客户端将先弹出确认卡。",
          },
        },
        required: ["analysis_type", "question", "explicit_request"],
      },
    },
  },
]);
