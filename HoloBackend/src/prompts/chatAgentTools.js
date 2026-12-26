/**
 * Holo 1.2.3+ 原生 Tool Calling 自由对话（purpose: "chat_agent"）原子工具真源。
 *
 * 设计纪律：
 * 1. 保持 6 个正交、扁平参数的原子工具（查询 / 任务 / 财务 / 生活记录 / 专注与上下文 / 深度分析），
 *    避免重演 27 选 1 膨胀，最大化 Flash 级模型的工具调用精准率。
 * 2. 确定性规则（日期换算、历史截断、退款净额、分类匹配、三档风险门控、撤销快照）全由客户端本地执行器兜底；
 *    模型只传自然语义参数，不自己算日期和金额。
 * 3. 客户端接入时以此文件为唯一契约参考，并配套同步跨端契约测试（ChatAgentContractTests.swift）。
 */

export const CHAT_AGENT_TOOL_NAMES = Object.freeze([
  "query_life_data",
  "manage_tasks",
  "manage_finance",
  "manage_life_records",
  "manage_focus_and_context",
  "launch_deep_analysis",
]);

export const CHAT_AGENT_TOOLS = Object.freeze([
  {
    type: "function",
    function: {
      name: "query_life_data",
      description:
        "查询用户本地全模块生活数据与长期记忆：任务日程（含备注/子步骤/清单/已完成历史）、账单与预算（含明细/备注/账户余额/项目/标签与对象）、习惯打卡（含备注/完成率/历史记录）、目标进度（含描述/关联项）、想法心情（含标签与主题）、纪念日（含备注/周年数）、专注记录、健康睡眠运动身体负荷、长期记忆与过往偏好（domain=\"memory\"）、长期事情与待解事项（domain=\"matters\"）、系统日历事件（domain=\"calendar\"，只读；其中由 Holo 任务同步到「Holo」日历的镜像事件可以调整）、今日重点安排，以及跨全模块关键词检索（domain=\"all\"）。仅在用户需要了解自己的真实数据、查看或调整日历日程、或回溯过往记忆时调用；纯闲聊、情绪倾诉或通用知识问答不要调用。",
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
              "matters",
              "calendar",
              "overview",
              "all",
            ],
            description:
              "要查询的生活领域；回溯用户长期偏好、过往观点与记忆时填 memory；查看跨天长期事情与待解事项填 matters；用户提到日历、日历上的会议/约会/日程，或要查看、调整、取消日历事件时先填 calendar（看清哪条能改、哪条只读）；按人名/事件名/关键词跨模块检索或不确定归属模块时填 all；查看今日综合安排填 overview。",
          },
          time_scope: {
            type: "string",
            description:
              "时间范围，如 today、tomorrow、yesterday、this_week、last_week、next_week、this_month、last_month、recent_7d、recent_30d、recent_90d、recent_3m、this_year、last_year、overdue、all，具体月份 YYYY-MM（如 2026-10），具体日期 YYYY-MM-DD，或日期区间 YYYY-MM-DD..YYYY-MM-DD。",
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
              "可选筛选词，可匹配分类、商户、备注、财务项目、标签/对象、人名、事件名、任务/习惯/目标/想法/专注/事情关键词。",
          },
          exclude_keyword: {
            type: "string",
            description:
              "可选排除词，用于在财务查询中剔除匹配某项目、标签、分类、商户或备注的记录（如「日本旅游」；多个词用逗号分隔）。",
          },
          item_keyword: {
            type: "string",
            description:
              "可选商品名筛选词（购物小账场景，如「咖啡豆」「肥牛卷」「饭团」）。",
          },
          merchant: {
            type: "string",
            description:
              "可选商家名称筛选词（购物小账场景，如「山姆」「青石街便利店」）。",
          },
          account: {
            type: "string",
            description:
              "可选账户或账本项目筛选词（如「招商银行」「家庭账本」）。",
          },
          category: {
            type: "string",
            description:
              "可选分类筛选词（匹配主账单分类或商品分类）。",
          },
          analysis_focus: {
            type: "string",
            enum: [
              "receipt_items",
              "item_frequency",
              "item_price",
              "item_structure",
              "item_replenishment",
            ],
            description:
              "可选购物小账分析重点：receipt_items(单笔/跨票商品明细回查)、item_frequency(购买频率与间隔)、item_price(同款历史价格与单位价变化)、item_structure(商品消费结构与排行)、item_replenishment(补货建议，仅建议不自动建提醒)。",
          },
          compare_scope: {
            type: "string",
            description:
              "可选对比期时间范围（用于 item_structure 对比「哪些买得比上个月勤」，如 last_month 或 YYYY-MM）。",
          },
          top_n: {
            type: "integer",
            description:
              "可选排行数量（仅 item_structure 使用，默认 10，最大 50）。",
          },
          transaction_id: {
            type: "string",
            description:
              "可选单笔小票或账单 ID（来自对话上下文或候选清单）；传入后精确锁定该单笔账单，绝不与其他账单合并。",
          },
          receipt_scope: {
            type: "string",
            enum: ["single", "aggregate"],
            description:
              "可选小票查询粒度：用户指明「这单/那张/刚才那张」时传 single（若命中多张账单会返回候选请用户先选，不默认合并）；多单汇总时传 aggregate 或不传。",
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
        "操作用户的任务与日程：新建（含强提醒、多条提前/绝对提醒、计划时间段、重复任务、子任务、标签与清单）、修改（改时间/时间段/标题/象限/提醒/强提醒/清单）、延期、标记完成或撤销完成、归档/取消归档、增删/勾选/等待子任务、管理清单、删除，以及批量调整或批量删除。客户端会自动执行三档风险门控。带计划时间段的任务会同步为「Holo」日历上的事件，改它们的计划时间段或标题就是改对应的日历事件（先用 query_life_data 的 domain=\"calendar\" 查到 holo_task_id，再用 target_task_id 精确锁定）；用户其他日历里的事件只能查看，本工具改不了，不要尝试。",
      parameters: {
        type: "object",
        properties: {
          action: {
            type: "string",
            enum: [
              "create",
              "update",
              "complete",
              "uncomplete",
              "postpone",
              "archive",
              "unarchive",
              "delete",
              "modify_items",
              "complete_item",
              "wait_item",
              "manage_list",
              "batch_update",
              "batch_delete",
            ],
            description:
              "操作类型。modify_items 增删子条目；complete_item 勾选或取消勾选某条子任务；wait_item 把子任务设为「先等等」或恢复；manage_list 新建/重命名/归档清单。",
          },
          title: {
            type: "string",
            description: "新建任务时的标题，或修改后的新标题。",
          },
          target_keyword: {
            type: "string",
            description: "定位已有任务的关键词（如会议名、清单名）。",
          },
          target_task_id: {
            type: "string",
            description:
              "可选：精确锁定目标任务的 ID，适用于 action=update / delete。调整日历事件时传 query_life_data(domain=\"calendar\") 返回的 holo_task_id；也可传 domain=\"tasks\" 里带计划时间段任务的 task_id。传入后不再按 target_keyword 匹配。",
          },
          target_time_scope: {
            type: "string",
            description: "定位已有任务时的原时间范围（如 today、tomorrow、last_week、overdue）。",
          },
          due_date: {
            type: "string",
            description: "目标截止日期或时间（如 tomorrow 14:00、this_friday、next_monday、或 YYYY-MM-DD HH:mm）。",
          },
          planned_start: {
            type: "string",
            description: "计划开始时间（时间块起点，如 tomorrow 14:00 或 YYYY-MM-DD HH:mm）。调整日历事件的时间用本参数：只传开始时间时沿用原时长。",
          },
          planned_end: {
            type: "string",
            description: "计划结束时间（时间块终点，须与开始同日且晚于开始时间）。",
          },
          postpone_days: {
            type: "integer",
            description: "仅 postpone 时可选：顺延天数（如推迟 1 天填 1，推迟 3 天填 3）。",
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
            description: "是否开启普通提醒。",
          },
          strong_reminder: {
            type: "boolean",
            description: "是否开启闹钟级强提醒（iOS 26+ 生效；开启时若无提醒会自动补一条默认提醒）。",
          },
          reminder_offsets_minutes: {
            type: "array",
            items: { type: "integer" },
            description: "相对截止时间提前提醒的分钟数列表（支持多条，如 [0, 15, 60] 表示准时+提前15分钟+提前1小时）。",
          },
          reminder_times: {
            type: "array",
            items: { type: "string" },
            description: "自定义绝对提醒时刻列表（如 [\"tomorrow 09:00\", \"2026-12-18 18:00\"]）。",
          },
          subtasks: {
            type: "array",
            items: { type: "string" },
            description: "可选子任务列表。",
          },
          list_name: {
            type: "string",
            description: "可选清单名称（如「日本旅行」「工作」）。",
          },
          list_action: {
            type: "string",
            enum: ["create", "rename", "archive"],
            description: "仅 manage_list 时使用：新建、重命名或归档清单。",
          },
          new_list_name: {
            type: "string",
            description: "仅 manage_list 重命名时使用：清单新名称。",
          },
          tags: {
            type: "array",
            items: { type: "string" },
            description: "可选任务标签列表。",
          },
          repeat_type: {
            type: "string",
            enum: ["daily", "weekly", "monthly", "yearly", "weekdays", "custom"],
            description: "重复周期：daily(每天)、weekly(每周)、monthly(每月)、yearly(每年)、weekdays(工作日)、custom(自定义星期几)。非重复任务不填。",
          },
          repeat_interval: {
            type: "integer",
            description: "重复间隔（默认 1，如每 2 天填 2）。",
          },
          repeat_weekdays: {
            type: "array",
            items: { type: "integer" },
            description: "每周或自定义重复的星期几数组，1=周一、2=周二…7=周日（如每周一三五填 [1,3,5]）。",
          },
          repeat_month_day: {
            type: "integer",
            description: "每月重复的日期（1~31，如每月15号填 15）。",
          },
          add_items: {
            type: "array",
            items: { type: "string" },
            description: "仅 modify_items 时使用：要新增的子条目列表。",
          },
          remove_items: {
            type: "array",
            items: { type: "string" },
            description: "仅 modify_items 时使用：要删除的子条目列表。",
          },
          item_title: {
            type: "string",
            description: "仅 complete_item / wait_item 时使用：目标子任务标题关键词。",
          },
          item_completed: {
            type: "boolean",
            description: "仅 complete_item 时使用：true 勾选完成（默认），false 取消完成。",
          },
          wait_note: {
            type: "string",
            description: "仅 wait_item 时使用：等待原因说明。",
          },
          wait_review_date: {
            type: "string",
            description: "仅 wait_item 时使用：提醒回看时间。",
          },
          wait_resume: {
            type: "boolean",
            description: "仅 wait_item 时使用：true 表示结束等待恢复子任务。",
          },
          notes: {
            type: "string",
            description: "可选任务备注。",
          },
          confirmed: {
            type: "boolean",
            description:
              "删除单条任务二次确认后传 true；创建/完成或顺延/取消补货提醒（reminder_kind=\"replenishment\"）必须在用户明确确认商品和时间后才传 true；首次删除或未确认勿传 true。",
          },
          reminder_kind: {
            type: "string",
            enum: ["general", "replenishment"],
            description:
              "可选提醒类型：普通任务填 general 或不填；购物补货提醒填 replenishment（action=complete 可关闭或顺延旧提醒，客户端执行默认 09:00、拒绝过去时间、查重、防静默改期、授权与失败回滚）。",
          },
          item_name: {
            type: "string",
            description:
              "仅补货提醒使用：用户明确确认要提醒补货的商品名称（如「咖啡豆」）。",
          },
          reschedule_confirmed: {
            type: "boolean",
            description:
              "仅当同一商品已存在不同日期的补货提醒、且用户明确同意改期时传 true；否则严禁静默改期。",
          },
          inference_headline: {
            type: "string",
            description:
              "可选（≤14字）：仅当本次归类/时间/关联确实借助了用户的个人档案、长期记忆或活跃上下文做出隐性推断时填写简短标题；常规直白记录必须留空。",
          },
          inference_reason: {
            type: "string",
            description:
              "可选（≤45字）：与 inference_headline 成对填写，用一句自然中文说明依据与结论（严禁编造上下文未出现的事实）；常规直白记录必须留空。",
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
        "操作用户的财务账单、账户、预算与项目：记支出/收入（含标签、项目、分期）、账户间转账、记退款冲抵原支出、修改或删除已有账单、设置/删除预算（周/月/年）、账户余额对账校准、管理订阅/固定支出/大件持有与使用打卡、管理专项财务项目、管理账户（含信用卡账单日还款日）与收支分类。",
      parameters: {
        type: "object",
        properties: {
          action: {
            type: "string",
            enum: [
              "record_expense",
              "record_income",
              "record_transfer",
              "record_refund",
              "update_transaction",
              "delete_transaction",
              "set_budget",
              "delete_budget",
              "reconcile_account",
              "manage_spending_project",
              "manage_finance_project",
              "manage_account",
              "manage_category",
              "manage_receipt_ai_preferences",
            ],
            description: "财务操作类型。",
          },
          amount: {
            type: "number",
            description: "金额（正数，单位默认人民币元；reconcile_account 时为账户当前实际余额）。",
          },
          category: {
            type: "string",
            description: "分类名称（如餐饮、咖啡、交通、购物、工资等）。",
          },
          parent_category: {
            type: "string",
            description: "仅 manage_category 新建二级分类时使用：所属一级分类名称。",
          },
          category_type: {
            type: "string",
            enum: ["expense", "income"],
            description: "仅 manage_category 时使用：支出分类或收入分类。",
          },
          note: {
            type: "string",
            description: "账单备注、商户名称或项目说明。",
          },
          date: {
            type: "string",
            description: "账单发生日期（today、yesterday 或 YYYY-MM-DD）。",
          },
          account: {
            type: "string",
            description: "支付、收款、转出或待管理账户名（如微信、支付宝、招商银行）。",
          },
          to_account: {
            type: "string",
            description: "仅 record_transfer 时使用，转入目标账户名。",
          },
          transfer_fee: {
            type: "number",
            description: "仅 record_transfer 时可选，转账手续费（元）。",
          },
          tags: {
            type: "array",
            items: { type: "string" },
            description: "账单标签列表（如 [\"出差\", \"请客\"]）。",
          },
          target_keyword: {
            type: "string",
            description: "定位已有账单、订阅/大件、项目或分类的关键词（如吃饭、打车、咖啡、Netflix）。",
          },
          target_date: {
            type: "string",
            description: "修改、删除或退款定位原账单时的原日期范围（如 today、yesterday 或 YYYY-MM-DD）。",
          },
          confirmed: {
            type: "boolean",
            description: "仅当用户明确二次确认删除已有账单/项目时填 true；首次请求删除不要填 true。",
          },
          budget_period: {
            type: "string",
            enum: ["monthly", "weekly", "yearly"],
            description: "仅 set_budget / delete_budget 时使用，预算周期。",
          },
          project: {
            type: "string",
            description: "可选财务项目名称（如「日本旅行」「装修」）。",
          },
          installment_periods: {
            type: "integer",
            description: "分期付款期数（大于 1 时自动启用分期记账，如分 6 期填 6、分 12 期填 12）。",
          },
          installment_fee_per_period: {
            type: "number",
            description: "可选，分期每期手续费（元）。",
          },
          installment_first_due_date: {
            type: "string",
            description: "可选，分期首期还款日期（today 或 YYYY-MM-DD）。",
          },
          sub_action: {
            type: "string",
            description:
              "管理类子动作：manage_spending_project(create/pause/resume/record_usage/delete)；manage_finance_project(create/complete/archive/delete)；manage_account(create/archive/unarchive/set_default/update_credit_card)；manage_category(create/rename)；manage_receipt_ai_preferences(save_alias/remove_alias/exclude_receipt/include_receipt)。",
          },
          alias_source: {
            type: "string",
            description: "仅 manage_receipt_ai_preferences 的 save_alias/remove_alias 使用：待归并的原始商品名。",
          },
          alias_target: {
            type: "string",
            description: "仅 manage_receipt_ai_preferences 的 save_alias 使用：用户确认归并到的标准商品名。",
          },
          transaction_id: {
            type: "string",
            description: "仅 manage_receipt_ai_preferences 的 exclude_receipt/include_receipt 使用：要隐藏或恢复 AI 分析的小票账单 ID。",
          },
          name: {
            type: "string",
            description: "新建或目标订阅/大件名称、财务项目名或分类名。",
          },
          new_name: {
            type: "string",
            description: "重命名分类或项目时的新名称。",
          },
          spending_mode: {
            type: "string",
            enum: ["subscription", "installment", "one_off"],
            description: "仅 manage_spending_project 创建时使用：subscription(订阅)、installment(分期)、one_off(大件持有)。",
          },
          frequency: {
            type: "string",
            enum: ["weekly", "monthly", "quarterly", "yearly"],
            description: "仅 manage_spending_project 创建订阅/分期时使用：扣款频率。",
          },
          auto_generate: {
            type: "boolean",
            description: "仅 manage_spending_project 时可选：是否到期自动生成账本流水。",
          },
          reminder_lead_days: {
            type: "integer",
            description: "到期提前提醒天数（订阅/分期或信用卡还款提醒）。",
          },
          lifespan_days: {
            type: "integer",
            description: "仅 manage_spending_project(one_off 大件持有) 时可选：预计使用寿命天数。",
          },
          account_type: {
            type: "string",
            enum: ["cash", "digital_wallet", "savings", "debit", "credit", "other"],
            description: "仅 manage_account 创建账户时使用：账户类型。",
          },
          credit_limit: {
            type: "number",
            description: "仅信用卡账户可选：信用额度（元）。",
          },
          billing_day: {
            type: "integer",
            description: "仅信用卡账户可选：每月账单日（1~31）。",
          },
          due_day: {
            type: "integer",
            description: "仅信用卡账户可选：每月还款日（1~31）。",
          },
          inference_headline: {
            type: "string",
            description:
              "可选（≤14字）：仅当本次归类/挂靠确实借助了用户的个人档案、长期记忆、活跃习惯或隐性语境（如认出「大福」是宠物而归入宠物）时填写简短点题词；常规直白记账（如午饭→餐饮）必须留空。",
          },
          inference_reason: {
            type: "string",
            description:
              "可选（≤45字）：与 inference_headline 成对填写，一句自然中文说明为什么这样归类（只能引用上下文真实存在的事实，严禁编造细节）；常规直白记账必须留空。",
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
        "管理用户的习惯、目标、想法心情与纪念日：习惯（新建/编辑/强提醒/暂停恢复/归档删除/打卡/补卡/取消打卡）、目标（新建/修改/删/重新激活/关联与解绑任务或习惯/记录量化进度/开关AI可见与主动提醒）、想法心情（新建带心情和标签/编辑/归档/删除/从想法提任务）、记录体重、纪念日（新建/修改/提醒与自动准备任务/置顶/删除/写年轮记录）。",
      parameters: {
        type: "object",
        properties: {
          action: {
            type: "string",
            enum: [
              "check_in_habit",
              "retroactive_check_in",
              "cancel_check_in",
              "create_habit",
              "update_habit",
              "pause_habit",
              "resume_habit",
              "archive_habit",
              "delete_habit",
              "record_mood",
              "create_note",
              "update_note",
              "archive_note",
              "delete_note",
              "extract_tasks_from_note",
              "record_weight",
              "create_anniversary",
              "update_anniversary",
              "delete_anniversary",
              "add_anniversary_ring",
              "create_goal",
              "update_goal",
              "delete_goal",
              "toggle_goal_visibility",
              "link_task_to_goal",
              "link_habit_to_goal",
              "unlink_from_goal",
              "log_metric_value",
            ],
            description: "记录或管理动作类型。",
          },
          title: {
            type: "string",
            description: "习惯名、纪念日标题、目标标题或笔记标题。",
          },
          target_keyword: {
            type: "string",
            description: "修改/暂停/归档/删除已有习惯、想法、纪念日或目标时的定位关键词。",
          },
          content: {
            type: "string",
            description: "想法正文、心情说明、习惯备注、纪念日备注或年轮留念文字。",
          },
          value: {
            type: "number",
            description: "习惯打卡数值、目标量化数值或体重数字（单位 kg，用户说斤时自动除以 2 换算为 kg）。",
          },
          mood: {
            type: "string",
            enum: ["great", "good", "okay", "low", "stressed", "tired", "anxious"],
            description: "心情状态（record_mood 或 create_note 附带心情时使用）。",
          },
          date: {
            type: "string",
            description:
              "记录、补卡或纪念日日期（today、yesterday 或 YYYY-MM-DD）。用户说农历（如「农历八月初五」「闰四月初一」）时原样填入，不要换算公历。",
          },
          tags: {
            type: "array",
            items: { type: "string" },
            description: "想法或心情标签列表。",
          },
          frequency: {
            type: "string",
            enum: ["daily", "weekly", "monthly"],
            description: "仅 create_habit / update_habit 时使用：习惯频率。",
          },
          target_count: {
            type: "integer",
            description: "仅 create_habit / update_habit 时使用：每周或每月目标次数。",
          },
          unit: {
            type: "string",
            description: "数值型习惯或量化目标的单位（如 ml、分钟、公里、页、kg、元）。",
          },
          target_value: {
            type: "number",
            description: "数值型习惯每日目标值或量化目标的目标值。",
          },
          is_bad_habit: {
            type: "boolean",
            description: "仅 create_habit 时可选：true 表示戒除类坏习惯（如戒宵夜、戒烟）。",
          },
          reminder_time: {
            type: "string",
            description: "习惯独立提醒时间（如 08:30、21:00；填 off 或空串关闭提醒）。",
          },
          strong_reminder: {
            type: "boolean",
            description: "是否开启习惯闹钟级强提醒（iOS 26+，开启时自动切换为独立提醒模式）。",
          },
          pause_until: {
            type: "string",
            description: "仅 pause_habit 时可选：暂停截止日期（如 next_monday 或 YYYY-MM-DD；不填则需手动恢复）。",
          },
          anniversary_type: {
            type: "string",
            description: "仅 create_anniversary / update_anniversary 时可选：生日、纪念日、倒数日或里程碑。",
          },
          repeat_yearly: {
            type: "boolean",
            description: "仅纪念日操作时可选：是否每年重复。",
          },
          reminder_days_before: {
            type: "integer",
            description: "仅纪念日操作时可选：提前几天提醒（0 表示当天提醒）。",
          },
          generate_task: {
            type: "boolean",
            description: "仅纪念日操作时可选：是否在提醒时自动生成准备任务。",
          },
          is_pinned: {
            type: "boolean",
            description: "仅纪念日操作时可选：是否置顶展示。",
          },
          enable: {
            type: "boolean",
            description: "开关参数：toggle_goal_visibility(允许AI参考)、纪念日提醒开关等。",
          },
          goal_title: {
            type: "string",
            description: "目标名称关键词（goal 相关操作使用）。",
          },
          goal_kind: {
            type: "string",
            enum: ["process", "cumulative", "target", "maintain"],
            description: "仅 create_goal 时可选：过程型(process)、累积型(cumulative)、达标型(target)、保持型(maintain)。",
          },
          goal_domain: {
            type: "string",
            enum: ["study", "health", "career", "finance", "life", "project", "other"],
            description: "仅 create_goal 时可选：目标领域。",
          },
          deadline: {
            type: "string",
            description: "仅 create_goal 时可选：目标截止日期。",
          },
          goal_field: {
            type: "string",
            enum: ["title", "deadline", "summary", "desiredOutcome", "motivation", "status", "proactiveNudge"],
            description: "仅 update_goal 时使用：要修改的目标字段。",
          },
          goal_value: {
            type: "string",
            description: "仅 update_goal 时使用：修改后的新值（status 填 active/completed/paused；proactiveNudge 填 true/false）。",
          },
          target_title: {
            type: "string",
            description: "关联/解绑目标或记录数值时的对象名（任务标题或习惯名称）。",
          },
          confirmed: {
            type: "boolean",
            description: "仅当用户明确二次确认删除习惯/目标/想法/纪念日时填 true；首次请求删除不要填 true。",
          },
          inference_headline: {
            type: "string",
            description:
              "可选（≤14字）：仅当本次习惯打卡/生活记录确实借助了个人档案、长期记忆或隐性映射（如用户未提习惯原名却精准对应到活跃习惯）时填写；常规直白记录必须留空。",
          },
          inference_reason: {
            type: "string",
            description:
              "可选（≤45字）：与 inference_headline 成对填写，一句自然中文说明推断依据（严禁编造未出现的事实）；常规直白记录必须留空。",
          },
        },
        required: ["action"],
      },
    },
  },
  {
    type: "function",
    function: {
      name: "manage_focus_and_context",
      description:
        "控制专注番茄钟（开始/暂停/继续/放弃/进入休息/结束/删除专注记录）、治理长期记忆（确认/纠偏改写/标为过时/标为不准确/停用/彻底遗忘/恢复），以及管理跨天长期「事情（Matter）」（新建/完成/归档/重开/把待解事项一键转成任务）。",
      parameters: {
        type: "object",
        properties: {
          action: {
            type: "string",
            enum: [
              "start_focus",
              "pause_focus",
              "resume_focus",
              "give_up_focus",
              "begin_rest",
              "finish_focus",
              "delete_focus_session",
              "confirm_memory",
              "correct_memory",
              "mark_memory_outdated",
              "mark_memory_inaccurate",
              "disable_memory",
              "forget_memory",
              "restore_memory",
              "create_matter",
              "complete_matter",
              "archive_matter",
              "reopen_matter",
              "convert_open_loop_to_task",
            ],
            description: "专注控制、长期记忆治理或事情管理动作。",
          },
          duration_minutes: {
            type: "integer",
            description: "仅 start_focus 时可选：专注时长（分钟，默认 25）。",
          },
          rest_minutes: {
            type: "integer",
            description: "仅 start_focus 时可选：休息时长（分钟，默认 5）。",
          },
          focus_theme: {
            type: "string",
            enum: ["incense", "moonPhase", "inkWash", "tide", "growthRing"],
            description: "仅 start_focus 时可选：纸本动效主题（incense线香、moonPhase月相、inkWash墨晕、tide潮汐、growthRing年轮）。",
          },
          binding_type: {
            type: "string",
            enum: ["none", "task", "habit"],
            description: "仅 start_focus 时可选：自由专注(none)、绑定任务(task)或绑定习惯(habit)。",
          },
          target_keyword: {
            type: "string",
            description: "定位绑定任务/习惯、待治理的长期记忆、或目标「事情」/待解事项的关键词。",
          },
          title: {
            type: "string",
            description: "新建「事情」的标题，或待转任务的待解事项关键词。",
          },
          content: {
            type: "string",
            description: "纠偏后的新记忆陈述、不准确原因说明、或新建「事情」的说明。",
          },
          confirmed: {
            type: "boolean",
            description: "仅当用户明确二次确认删除专注记录或彻底遗忘记忆时填 true。",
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
