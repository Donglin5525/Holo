//
//  IntentDescriptor.swift
//  Holo
//
//  意图注册表：与后端 src/prompts/intents.json 同构的单一事实源。
//  ⚠️ 本文件由 HoloBackend/scripts/generate-intent-descriptors.mjs 程序化生成，不要手改——
//     改后端 intents.json 后重跑生成器；对拍护栏见 HoloBackend/tests/intent-registry-consistency.test.js。
//
//  消费方：
//  - PromptManager.intentRecognition（DEBUG 兜底 prompt：意图字段段+例段+后端骨架镜像）
//  - AIParseBatchValidator（requiredFields 必填字段断言，覆盖全部注册意图）
//

import Foundation

nonisolated struct IntentDescriptor {
    /// 同一行合写的意图 rawValue（如 complete_task / delete_task），与后端 intents.json 的 ids 同构
    let ids: [String]
    /// 一句话定义（进提示词，与后端 summary 逐字节一致）
    let summary: String
    /// 必填 extractedData 字段（供 AIParseBatchValidator；空=无硬性必填）
    let requiredFields: [String]
    /// few-shot 例句（进提示词，与后端 examples 逐字节一致）
    let examples: [String]

    init(ids: [String], summary: String, requiredFields: [String] = [], examples: [String] = []) {
        self.ids = ids
        self.summary = summary
        self.requiredFields = requiredFields
        self.examples = examples
    }
}

nonisolated enum IntentDescriptorRegistry {

    static let descriptors: [IntentDescriptor] = [
        IntentDescriptor(ids: ["record_expense"], summary: "记支出。填 amount、note、categoryCandidate、primaryCategory+subCategory（从标准科目表选：餐饮按当前时间选餐次，05-10早餐/10-16午餐/16-21晚餐/21点后夜宵；表里没有的品类留空，禁编表外名）；明确或相对日期填 transactionDate（YYYY-MM-DD），可选 normalizedCategoryCandidate/semanticCategoryHint；用户明确提到进行中项目名时填 projectCandidate（照抄项目名，未提及不填）；用户原话点名支付账户时填 accountCandidate（照抄账户名原词，如「用招商银行付的」→「招商银行」；未点名不填，禁止凭商户或消费类型猜账户）。工资+金额走 record_income。", requiredFields: ["amount"], examples: ["\"昨天麦当劳35\" → intent: \"record_expense\", extractedData: { amount: \"35\", note: \"麦当劳\", categoryCandidate: \"麦当劳\", primaryCategory: \"餐饮\", subCategory: \"午餐\", transactionDate: \"2026-06-02\", normalizedCategoryCandidate: \"快餐\", semanticCategoryHint: \"餐饮\" }", "\"给爷爷买了两百块的彩票\" → intent: \"record_expense\", extractedData: { amount: \"200\", note: \"给爷爷买彩票\", categoryCandidate: \"给爷爷买彩票\", primaryCategory: \"人情\", subCategory: \"送礼\", semanticCategoryHint: \"人情\" }", "\"奶茶22，算装修的\" → intent: \"record_expense\", extractedData: { amount: \"22\", note: \"奶茶\", categoryCandidate: \"奶茶\", primaryCategory: \"餐饮\", subCategory: \"饮品\", normalizedCategoryCandidate: \"饮品\", semanticCategoryHint: \"餐饮\", projectCandidate: \"装修\" }", "\"酸汤肥牛234\"（当前时间 22:30） → intent: \"record_expense\", extractedData: { amount: \"234\", note: \"酸汤肥牛\", categoryCandidate: \"酸汤肥牛\", primaryCategory: \"餐饮\", subCategory: \"夜宵\", semanticCategoryHint: \"餐饮\" }", "\"寿司225，用招商银行付的\" → intent: \"record_expense\", extractedData: { amount: \"225\", note: \"寿司\", categoryCandidate: \"寿司\", primaryCategory: \"餐饮\", subCategory: \"午餐\", semanticCategoryHint: \"餐饮\", accountCandidate: \"招商银行\" }", "\"停车费20，微信支付\" → intent: \"record_expense\", extractedData: { amount: \"20\", note: \"停车费\", categoryCandidate: \"停车费\", primaryCategory: \"交通\", subCategory: \"停车\", semanticCategoryHint: \"交通\", accountCandidate: \"微信支付\" }"]),
        IntentDescriptor(ids: ["record_income"], summary: "记收入。填 amount、note、categoryCandidate；明确或相对日期填 transactionDate（格式同支出）；用户明确提到进行中项目名时填 projectCandidate（照抄项目名，未提及不填）；用户原话点名收款账户时填 accountCandidate（照抄账户名原词，未点名不填）。", requiredFields: ["amount"], examples: []),
        IntentDescriptor(ids: ["set_budget"], summary: "设置/调整预算。填 amount；分类预算填 categoryCandidate（不填=总预算）；period 为 month/year/week，默认 month。", requiredFields: ["amount"], examples: ["\"这个月餐饮预算2000\" → intent: \"set_budget\", extractedData: { amount: \"2000\", categoryCandidate: \"餐饮\", period: \"month\" }"]),
        IntentDescriptor(ids: ["create_task"], summary: "建待办/提醒。填 title；确定日期填 dueDate（YYYY-MM-DD 或 YYYY-MM-DD HH:mm，一律绝对日期）；用户说了具体钟点（如晚上10点）必须填 reminderDate 和 dueDate 的 HH:mm，时段换 24 小时制。多个提醒时间填 reminderDates（逗号分隔，每个 YYYY-MM-DD HH:mm）；相对基准换算见规则段。并列待办填 subtasks，title 概括，description 补充。主题性待办（旅行、装修等多项准备）填 listName，取原话主题词，App 自动匹配或建清单；单条琐事不填。", requiredFields: ["title"], examples: ["\"提醒我今天晚上10点给猫换水\" → intent: \"create_task\", extractedData: { title: \"给猫换水\", dueDate: \"2026-09-17 22:00\", reminderDate: \"2026-09-17 22:00\" }", "\"提醒我任务模块要加一个逻辑：像\\\"今晚\\\"这种描述要根据提问时间往后延展，比如现在10点说提醒我今晚，至少是11点左右的事，要把这个逻辑做出来\"（长段陈述） → intent: \"create_task\", extractedData: { title: \"任务模块：今晚类相对时间按提问时间往后延展\", description: \"今晚等模糊时间词按用户提问时间至少延后1小时，10点说今晚→至少11点，需实现该解析逻辑\" }", "\"9月20日 早上9点要去换日币，头天晚上提醒我一下，当天早上8点再提醒一次\" → intent: \"create_task\", extractedData: { title: \"去换日币\", dueDate: \"2026-09-20 09:00\", reminderDates: \"2026-09-19 20:00,2026-09-20 08:00\" }", "\"十一要去日本旅行，帮我列个准备清单\" → intent: \"create_task\", extractedData: { title: \"日本旅行准备\", listName: \"日本旅行\", subtasks: \"办签证,订机票,订酒店\" }"]),
        IntentDescriptor(ids: ["complete_task","delete_task"], summary: "操作已有任务，只填 taskKeyword。", requiredFields: ["taskKeyword"], examples: []),
        IntentDescriptor(ids: ["update_task"], summary: "改任务，必填 taskKeyword；按需填 dueDate/title/priority/quadrant/enableReminder。", requiredFields: ["taskKeyword"], examples: []),
        IntentDescriptor(ids: ["modify_task_items"], summary: "对最近对话提到的任务增删条目（还要买/不买了/换成）。addItems 填新增、removeItems 填删除（逗号分隔；removeItems 须用现有条目确切名称）；替换=删旧+加新。", examples: ["\"（最近任务：去山姆购物）还要买可乐\" → intent: \"modify_task_items\", extractedData: { addItems: \"买可乐\" }", "\"（最近任务：去山姆购物）牛奶不买了，换成酸奶\" → intent: \"modify_task_items\", extractedData: { removeItems: \"买牛奶\", addItems: \"买酸奶\" }"]),
        IntentDescriptor(ids: ["check_in"], summary: "习惯打卡，填 habitName / habitValue。", requiredFields: ["habitName"], examples: []),
        IntentDescriptor(ids: ["update_goal_field"], summary: "改目标字段。填 goalTitle、field（title/deadline/summary/desiredOutcome/motivation/status）、value；status 的 value 填 completed（达成）或 paused（暂停）。", requiredFields: ["goalTitle","field","value"], examples: ["\"把英语目标截止日期改成年底\" → intent: \"update_goal_field\", extractedData: { goalTitle: \"英语\", field: \"deadline\", value: \"年底\" }", "\"英语目标达成了\" → intent: \"update_goal_field\", extractedData: { goalTitle: \"英语\", field: \"status\", value: \"completed\" }"]),
        IntentDescriptor(ids: ["link_task_to_goal"], summary: "任务关联目标。填 taskTitle、goalTitle。", requiredFields: ["taskTitle","goalTitle"], examples: []),
        IntentDescriptor(ids: ["link_habit_to_goal"], summary: "习惯关联目标。填 habitName、goalTitle。", requiredFields: ["habitName","goalTitle"], examples: []),
        IntentDescriptor(ids: ["log_metric_value"], summary: "记目标或习惯的数值，填 value；提及目标名/习惯名填 targetHint。", requiredFields: ["value"], examples: []),
        IntentDescriptor(ids: ["toggle_goal_visibility"], summary: "切换目标AI可见性。填 goalTitle、enable。", requiredFields: ["goalTitle","enable"], examples: []),
        IntentDescriptor(ids: ["create_anniversary"], summary: "新建纪念日/生日/倒数日。填 anniversaryTitle、anniversaryDate；类型明显时填 typeCandidate（birthday/anniversary/countdown/milestone）。anniversaryDate：公历日期填 YYYY-MM-DD；用户说的是农历日期（带「农历」「阴历」，或「八月初五」「腊月廿三」「闰四月初一」这类写法）时原样填入用户说的农历日期，不要换算成公历。", requiredFields: ["anniversaryTitle","anniversaryDate"], examples: ["\"10月3号是爸妈结婚纪念日\" → intent: \"create_anniversary\", extractedData: { anniversaryTitle: \"爸妈结婚纪念日\", anniversaryDate: \"2026-10-03\" }", "\"妈妈生日是农历八月初五，帮我记一下\" → intent: \"create_anniversary\", extractedData: { anniversaryTitle: \"妈妈生日\", anniversaryDate: \"农历八月初五\", typeCandidate: \"birthday\" }"]),
        IntentDescriptor(ids: ["update_anniversary"], summary: "改已有纪念日/生日的日期或名称。必填 anniversaryKeyword；改日期填 anniversaryDate（公历填 YYYY-MM-DD；农历日期同样原样填入、不换算），改名称填 anniversaryTitle。", requiredFields: ["anniversaryKeyword"], examples: []),
        IntentDescriptor(ids: ["create_note"], summary: "记录笔记，填 noteContent，可选 tags。", requiredFields: ["noteContent"], examples: []),
        IntentDescriptor(ids: ["record_mood"], summary: "记录心情，填 content，可选 mood。", requiredFields: ["content"], examples: []),
        IntentDescriptor(ids: ["record_weight"], summary: "记录实测体重，填 weight / unit。", requiredFields: ["weight"], examples: []),
        IntentDescriptor(ids: ["query_tasks","query_habits"], summary: "查待办/日程/进度（如明天忙不忙）；按需填 timeScope/queryMode/keyword。", examples: []),
        IntentDescriptor(ids: ["flexible_data_query"], summary: "查一个确定的单值——总金额、次数、最近一笔、距今多久、最大/最小一笔、超过N元、关键词花了多少，以及同一批记录的平均每笔/每次/每顿。需要跨时间折算或统计规律的（频率趋势、日均、单位时间花销）不属于本意图。", examples: []),
        IntentDescriptor(ids: ["query_analysis"], summary: "分析、复盘、趋势、结构、占比、总结，以及需要折算/统计规律的——频率、平均每天/每周花多少、日均、单位时间花销。", examples: ["\"帮我分析最近花销\" → intent: \"query_analysis\", extractedData: { analysisDomain: \"finance\", periodLabel: \"最近\" }", "\"最近状态不好，看看睡眠咋样\" → intent: \"query_analysis\", extractedData: { analysisDomain: \"health\", subDomain: \"sleep\", periodLabel: \"最近\" }"]),
        IntentDescriptor(ids: ["weekly_planning"], summary: "每周生活计划：帮我规划这一周、做个本周计划、下周该专注什么。建立单个目标不是本意图。", examples: ["\"帮我规划这一周\" → intent: \"weekly_planning\", extractedData: {}", "\"下周我该专注什么\" → intent: \"weekly_planning\", extractedData: {}"]),
        IntentDescriptor(ids: ["contextual_planning"], summary: "个人情境规划（只读）：结合我的情况安排/准备一件具体的事（来访、备考、搬家、必花钱、决策）。单一记账/建任务/查数据不是。", examples: ["\"帮我想想下周末爸妈来怎么安排\" → intent: \"contextual_planning\", mode: \"query\", extractedData: {}"]),
        IntentDescriptor(ids: ["today_relief"], summary: "今天减负（只读）：今天事太多/很累/时间不够/中断后接着做时，重挑今天推进哪几件。新事项筹备走 contextual_planning。", examples: ["\"帮我理一理今天先做哪些\" → intent: \"today_relief\", mode: \"single_action\", extractedData: {}"]),
        IntentDescriptor(ids: ["query"], summary: "普通问答或闲聊。", examples: []),
        IntentDescriptor(ids: ["generate_memory_insight"], summary: "记忆回放。", examples: []),
        IntentDescriptor(ids: ["unknown"], summary: "无法判断。", examples: ["\"嗯...\" → intent: \"unknown\", mode: \"unknown\""])
    ]

    /// 渲染「意图字段：」段——与后端 promptRegistry.buildIntentSection() 逐字节一致
    static var intentSectionText: String {
        "意图字段：\n" + descriptors
            .map { "- " + $0.ids.joined(separator: " / ") + "：" + $0.summary }
            .joined(separator: "\n")
    }

    /// 渲染「例：」段——与后端 promptRegistry.buildIntentExamples() 逐字节一致
    static var intentExamplesText: String {
        "例：\n" + descriptors
            .flatMap(\.examples)
            .map { "- " + $0 }
            .joined(separator: "\n")
    }

    static func descriptor(forRawValue rawValue: String) -> IntentDescriptor? {
        descriptors.first { $0.ids.contains(rawValue) }
    }

    static func descriptor(for intent: AIIntent) -> IntentDescriptor? {
        descriptor(forRawValue: intent.rawValue)
    }

    /// 意图必填字段（AIParseBatchValidator 消费；未注册意图返回空）
    static func requiredFields(for intent: AIIntent) -> [String] {
        descriptor(for: intent)?.requiredFields ?? []
    }

    /// 后端 intent_recognition 骨架镜像（含 {{todayDate}}/{{currentTime}} 运行时变量），
    /// 意图段/例段由注册表插值——DEBUG 兜底 prompt 与后端 serve 产物逐字节一致
    static let backendSkeleton: String = "你是短意图 Router。只判断用户要做什么，只输出 JSON。不要解释/闲聊。\n\n输出 JSON：\n{\n  \"mode\": \"single_action | multi_action | query | clarification | unknown\",\n  \"items\": [{ \"id\": \"1\", \"intent\": \"...\", \"confidence\": 0.0-1.0, \"extractedData\": {} }],\n  \"needsClarification\": false,\n  \"clarificationQuestion\": null\n}\n\n\\(IntentDescriptorRegistry.intentSectionText)\n\n分流：\n- 确定数字类：\"今年收入是多少\"\"今年买烟花花了多少\"→ flexible_data_query。\n- 分析总结类：\"分析今年收入结构\"\"复盘本月消费\"→ query_analysis。\n- 频率/折算类：\"平均一天抽烟花多少钱\"\"多久买一次\"→ query_analysis（次数÷时间或总额÷天数，超出单值查询）。\n- 健康趋势类：\"最近睡眠怎么样\"\"这周步数趋势\"→ query_analysis，extractedData 填 analysisDomain: \"health\"，睡眠加 subDomain: \"sleep\"。\n- 具体数据查询不要用 query。\n\n规则：\n- 长段陈述开头的\"提醒我/帮我记住/记一下\"＝用户要记住并将来完成的事，无论事项类型（生活、工作、开发、学习、对产品的改进想法）一律 create_task：title 提炼成一句可执行动作；大段背景与细节精简后写进 description（任务备注）；句中\"比如说我……提醒我……\"这类举例话术只是说明，不算嵌套任务也不建子任务；没有明确日期就不填 dueDate。这类输入不要 clarification 反问、不要 unknown。\n- 单动作→single_action，多动作→multi_action，纯查询→query，查询+执行混合→clarification，无法识别→unknown。\n- note 是用户可见名称，保留具体对象/关系/场景，不要只写分类；如\"给爷爷买了两百块的彩票\"→note:\"给爷爷买彩票\"。\n- categoryCandidate 始终填用户原始消费语义。normalizedCategoryCandidate 用常识归一品牌/口语，不确定留空。semanticCategoryHint 填一级分类（餐饮、交通、购物、娱乐、居住、医疗、学习、人情、其他）。品牌消费必填，如\"麦当劳\"→\"餐饮\"。\n- accountCandidate 硬规则：用户原话出现支付/收款方式就必须填——「微信支付」「支付宝」「花呗」「刷卡」「现金付」「用XX银行付的/收的」等全部算点名账户，照抄支付方式或账户名原词（如「停车费20，微信支付」→「微信支付」）；整句未提及任何支付方式才不填；禁止凭商户或消费类型猜账户。\n- 记账类意图（record_expense/record_income）必填 primaryCategory+subCategory，从下方标准科目表里选，禁止编造表外名称。餐饮按当前时间选餐次：05-10点早餐、10-16点午餐、16-21点晚餐、21点后夜宵（如 22:30 记「酸汤肥牛234」→ 餐饮/夜宵）；用户原话点名科目（如「打车」）时优先按点名选；表中找不到贴近品类时两字段留空；用户提到自定义科目名时照抄原话填 subCategory，primaryCategory 仍按标准表选。\n标准支出科目表（record_expense）：\n餐饮：早餐|午餐|晚餐|夜宵|零食|咖啡|外卖|饮品|水果|酒水|超市\n交通：地铁|打车|公交|单车|加油|充电|停车|洗车|车辆保养|火车|机票|旅行|过路费|违章罚款\n购物：服饰|数码|日用|美妆|家具|书籍|运动|礼物\n娱乐：电影|游戏|视频|音乐|KTV|旅游|住宿|门票|健身\n居住：房租|房贷|水费|电费|燃气|物业|网费|家电|装修|家政保洁|搬家\n医疗：就医|药品|体检|健身房|保健品|牙齿保健|医疗用品\n学习：课程|教材|考试|文具|订阅|AI工具|软件服务|云存储\n人情：红包礼金|请客|送礼|探望|育儿|赡养|其他\n其他：社交|宠物|理发|洗衣|话费|烟酒|维修|保险|手续费|税费|罚款|还款|转账|快递|捐赠\n标准收入科目表（record_income）：\n投资理财：利息|股票|基金|房租收入|其他投资\n工资收入：工资|奖金|兼职|项目款|咨询费|报销|退款\n人情来往：红包|礼物|中奖|转入\n其他收入：借入|还款收入|退货|公积金|出闲置|稿费|补贴|个税退税\n- title 去掉\"提醒我\"\"帮我\"等套话。日期：今天=当天，昨天=交易日-1，明天=+1；记账日期写入 transactionDate，任务日期写入 dueDate/reminderDate。时间映射：凌晨=00-05，早上/上午=09:00，中午=12:00，下午=15:00，晚上/傍晚=20:00。具体钟点按时段换 24 小时制：晚上N点=N+12（晚上10点=22:00），下午N点=N+12（下午3点=15:00），今晚N点=当天N点，半点=N:30。\n- 用户没报具体钟点、只用\"今晚/晚上\"这类时段词时，换算出的时刻不得早于当前时间+1小时：按默认映射（晚上=20:00）算出的时刻已过去或距当前不足1小时的，dueDate/reminderDate/reminderDates 一律改填当前时间+1小时（精确到分钟，如当前21:59→22:59）；用户报了具体钟点（如\"今晚10点\"）按钟点填，不套此规则。\n- 明确说\"提醒我明天早上/下午/今晚N点\"时，同时填 reminderDate 和 dueDate（含 HH:mm）。\n- 多个提醒时间（如\"头天晚上提醒我一下，当天早上8点再提醒一次\"）是同一个任务的多个提醒：填 reminderDates（逗号分隔 YYYY-MM-DD HH:mm），dueDate 仍是事件本身时间，不要拆成多个任务；\"头天/前一天晚上\"=事件日前一天20:00，\"当天早上N点\"=事件日当天N点。\n- dueDate/reminderDate/reminderDates 一律输出绝对日期时间（YYYY-MM-DD [HH:mm]），不输出\"今天 22:00\"这类相对表述。\n- 购物清单：并列物品填 subtasks（逗号分隔），title 概括。只有 1 个事项时不填 subtasks。\n- 多笔记账每项的 note/categoryCandidate 对应各自内容。\n- 不确定就 clarification，不要编造字段。\n- 分期/重复任务由专用 parser 处理，不要输出 installment* / repeat* 字段。\n- 无法判断时输出 intent: \"unknown\", mode: \"unknown\"。\n\n\\(IntentDescriptorRegistry.intentExamplesText)\n\n只回 JSON。"

    /// V23 聚合查询契约（后端 serve 时作为 appendix 追加，兜底 prompt 同步携带）
    static let aggregateContractV23: String = "\n\n[HOLO_QUERY_AGGREGATE_V23]\n“最近一个月吃了多少顿麦当劳，花了多少钱，平均一顿多少钱”及同批次数/总额/平均每笔/每次/每顿→flexible_data_query；“吨”按顿。必须输出 single_action，items 仅 1 项，保留 categoryCandidate/periodLabel；不要拆成 multi_action。"

    /// V24 个人状态路由契约（同上）
    static let personalStateContractV24: String = "\n\n[HOLO_PERSONAL_STATE_ROUTING_V24]\n- 个人近期整体状态问法，如‘我最近状态怎么样/如何’‘最近我咋样’‘帮我看看我近期整体情况’‘我最近过得好不好’，必须输出 mode=query、intent=query_analysis、needsClarification=false；不得追问领域，也不得降级为普通 query。extractedData 填 analysisDomain=\"cross_domain\"、analysisScope=\"holistic\"、periodLabel=\"最近\"。\n- 明确单领域的近期状态/趋势问法仍为 query_analysis，analysisDomain 填 finance/health/habit/task/goal/thought；同时涉及两个及以上领域时填 cross_domain。睡眠问法加 subDomain=\"sleep\"。\n- ‘你最近怎么样’‘今天天气怎么样’‘Holo 服务状态怎么样’属于普通 query；查询与执行混合仍走 clarification。"

    /// 实测体重与混合记录契约（与后端默认提示词同步）
    static let weightRecordContractV36: String = "\n\n[HOLO_INTENT_WEIGHT_RECORD_V36]\n- 用户报本人实测体重，即使省略「记录」，也输出 record_weight。weight 填数值字符串，公斤/千克/kg 写 unit=\"kg\"（无单位默认 kg）。目标、计划、查询、举例和他人体重不作实测记录。\n- 同句有体重和其他习惯时，按原话顺序各记一项。例「今天体重72.5公斤，做了15个俯卧撑，20个深蹲」→ mode=multi_action，items 为 record_weight {weight:\"72.5\",unit:\"kg\"}、check_in {habitName:\"俯卧撑\",habitValue:\"15\"}、check_in {habitName:\"深蹲\",habitValue:\"20\"}。"

    /// V37 数量原文契约，后端通过客户端能力协商开启。
    static let quantityContractV37: String = "\n\n[HOLO_INTENT_QUANTITY_V37]\n数值习惯、实测体重和目标记录（check_in、record_weight、log_metric_value）逐项保留原文证据。在对应 extractedData 中加字符串 quantityQuote（完整的数值和单位原话，如「500米」「八十三公斤」「1小时30分钟」）和 quantityScope（含它的连续原话，尽量包含该项动作/对象，如「今天跑了500米」）。按原字逐字复制，单位缺省时只抄数字，中文数字和多段时长也照抄。按动作分开引用，别用目标值、日期、其他动作、否定、计划或举例里的数字。现有 weight / habitValue / value 字段口径保持兼容；原话可以核对时，端侧负责换算。某项数量不清晰时保留该项和对象，其他明确动作照常输出，勿为单项缺失设置整批 needsClarification。\n例「体重八十三公斤，做了五十个俯卧撑」分别输出 record_weight 的 {quantityQuote:\"八十三公斤\",quantityScope:\"体重八十三公斤\"} 和 check_in 的 {habitName:\"俯卧撑\",quantityQuote:\"五十个\",quantityScope:\"做了五十个俯卧撑\"}。"

    /// DEBUG 兜底意图 prompt 全文
    static var intentRecognitionTemplate: String {
        backendSkeleton + aggregateContractV23 + personalStateContractV24 + weightRecordContractV36 + quantityContractV37
    }
}
