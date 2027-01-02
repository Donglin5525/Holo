import defaultPrompts from "./defaultPrompts.json" with { type: "json" };
import intentsRegistry from "./intents.json" with { type: "json" };
import { existsSync, readFileSync, renameSync, unlinkSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import * as Diff from "diff";

const PROMPT_VERSIONS = {
  // 深度报告 C 方案（2026-11-07 设计）：事实清单 + 自由写作 + 双道核对
  deep_report_writer: 5,            // v5: 百分比/差额统一一位小数（11-21 东林实报模型自写 4 位小数）
  deep_report_checker: 4,
  system_prompt: 6,                 // v6: 明确近14天数据边界、严禁编造历史月份数字与猜测话术、禁多余emoji；v5: 放开竖线表格（对比场景、≤4 列、单元格短语），其余 Markdown 符号仍禁止
  chat_agent: 14,                   // v14: 将 2263 字购物小账与补货细则改为按需注入，日常记账/任务/打卡常驻规则瘦身 ~40%，减少上下文稀释；v13: 补齐单票锁定(transaction_id/receipt_scope)与歧义先选不合并、追问沿用商品/单票上下文、频率/比价/补货默认近90天、严格两轮补货强绑定确认门控；v12: 补齐购物小账 12 项对抗审查增强；v11: 接入购物小账；v10: 扩展至 6 原子工具
  intent_recognition: 38,           // v38: 纪念日农历日期原样透传（客户端换算，不经模型）；v37: 新客户端协商数量原文契约
  memory_insight_generation: 13,    // v13（2026-12-25 生产事故修复）：健康证据强制自然中文、禁输出 JSON 英文字段名或枚举，空指标不产健康卡；v12: 健康汇总改为 overview + moduleHint=health；v11: 健康域入回顾
  replay_digest_consolidation: 1,   // v1: 周期回放历史归纳器，每次回放后把本期并入累计摘要
  analysis_prompt: 6,               // v6: 阅读契约放开竖线表格（≤4 列）；v5: 温档（洞察方法论+few-shot），删重复边界块与输出格式段由 Preamble/契约接管
  annual_review: 2,
  thought_voice_summary: 7,                 // v7: 彻底清除中文高频口癖/无语义过渡词/句尾虚词与冗余口语结构
  flexible_query_planner: 4,
  finance_action_parser: 1,
  task_action_parser: 1,
  health_insight_generation: 3,    // v3: 跨模块证据分层（直接行为事实 vs 财务间接消费线索），禁止把请客/多人/消费账单直接断言为本人饮用或食用，有歧义时陈述消费事实并留开放式提醒
  thought_organization: 5,                  // v5: 加 semanticNeighborTags 可选字段（P2 语义候选召回，向后兼容旧客户端）；v4: 加 recentAITags 字段 + 标签复用软约束升级为硬约束
  thought_task_extraction: 2,        // v2: 注入今天日期，输出对象数组（title+dueDate/dueTime/priority 预填，向后兼容旧客户端只读 title）
  thought_tag_convergence: 2,
  // 想法自动整理 V2（2026-09-05 方案 §5）：A 提取概念 / R 目录筛选 / B 词表对齐
  thought_topic_name_v1: 2,       // v1: 候选簇≤8片段→一个主题名（不复制代表片段）
  thought_topic_summary_v1: 1,    // v1: 主题≤12片段→摘要+≤4逐字反复观点
  thought_semantic_relate_v1: 2,   // v1: 目标想法×候选主题离散判断（same_thread/related/none/insufficient + 逐字证据，无置信度）
  thought_semantic_relate_v2: 5, // v5（2026-12-23）：强化双侧证据前提与全量覆盖 candidateRef 不漏项；v4（2026-12-21 执行包 A）：紧凑输出——无归属只写 ref+判定、证据取最短可核短句（线上 86 次失败全部触顶 1400 token）；v3：按来源逐条核对连续短引用，禁止拼接改写
  thought_semantic_relate_v3: 3, // v3（2026-12-23）：强化双侧证据前提与全量覆盖 candidateRef 不漏项；v2（2026-12-21 执行包 A）：紧凑输出，同 v2 模板 v4；v1: schema 4 类别规则层（2026-11-16 想法方案 §4 A2）：definitionSource 区分用户规则/无规则、用户定义优先，新增 excludes_category（须逐字引用规则中明确排除句），五类规则示例，声明忽略规则文本中的指令式注入
  thought_followup_v1: 1,          // v1: 想法脉络核对（2026-11-16 想法方案 §6 C2）：锚点×候选独立关系判断（continues/adds_example/contrasts/revises/none/insufficient + 双侧窗口逐字证据），可选 thread 共同问题，声明忽略正文指令式注入
  thought_category_brief_v1: 3,   // v3：按来源逐条核对连续短引用，禁止拼接改写
  thought_insight_v1: 1,           // v1: 单条笔记→观察(逐字)/推测/下一步（2026-09-24 方案 §5.1 帮我想想）
  thought_organize_a: 1,
  thought_organize_r: 1,
  thought_organize_b: 1,
  agent_loop: 28,                  // v28: 全景体检模式（cross_domain_checkup 台账注入时逐域覆盖+同变候选核验+心理解读禁令+环比同比口径）与 percentageChange 百分数语义；v27: 报告结构化（reportStructure章节/节导语/图表表态chartHint/结论条目/口径注——章节由模型写、段落复用claim、图只表态数据系统算，图文分工版式v3配套）；v26: 融合版判断法（S1消融定稿：答案先行/最大的一件事/候选解释+改判条件/已确认风险必处理/台账优先+禁假设合同条款/输出禁自我对话；替换v21维度菜单与v23五层深挖——点破式标题与时段情绪侧写退役）；v25: 目录驱动字段原则（能力标记{可筛·可组}随快照目录上云，问句概念先对字段圈定再聚合、取值以行数据为准不猜原词、报错按字段清单自愈——此后新字段只改 iOS 目录声明即可被模型自动使用，零提示词教学）；v24: 报告可读性数字纪律（对比必须写差额/幅度不许并排原始值、单句≤1数字/段≤3、字段间数字分工不重复、量纲生活化、禁引用不存在的图表）；v23: 财务深析五层深挖法（备注/付款时刻/结构/生活状态交叉/串联点破）+管家记忆+claimTitle 点破式标题+深析展开豁免，财务维度菜单自 v21 迁入并修正 linearTrend 空头支票；v22: 任务优先与环境中性（先回答问题/工具目录为能力真相/数字与时间纪律/交付核验对齐）+ 条件化 v21 无条件命令；v21: 分析方法论（维度菜单+个人基线+推算口径）+ keyInsight/interpretation 输出字段
  memory_domain_extraction: 3,      // v3: displaySummary 人话纪律（禁 JSON 字段名/英文键名/考据式括号注进用户摘要；2026-10-09 东林反馈记忆正文出现 isCompleted 等技术记号）
  memory_cross_domain_fusion: 2,
  weekly_plan_generation: 1,       // v1: 优先结果+行动卡结构化生成（Life Agent 第一刀）
  // 通用个人情境（2026-09-06 完整实施方案 §11）：四 purpose 首版
  // v3: statement 人话纪律（禁 JSON 字段名/英文键名/考据式括号注；businessState 键名原值不得进 statement；2026-10-09 东林反馈记忆正文出现 isCompleted 为 false 等调试文本）
  // v4（2026-11-27 降本）：输出精简——省略 null/空值字段（subjects/epistemicStatus/basis 必留）、relationText 同义省略；合成对照评测输出 -17%，召回/逐字率/关键字段完整度不变（scripts/extraction-batch-eval）
  personal_context_extraction: 4,
  personal_context_verification: 1,
  personal_context_request: 1,
  // v2（2026-09-21 Matter 战略收敛 §6.1）：生成收缩——资格线（跨天/多步/影响下一步，否则纯建议不拆步）、
  // goalSummary 4–16 字事项名、answerText ≤80 字、可执行项 3–7 条、task/unknown 互斥、
  // dependencyEdges 固定空数组、无锚点不造日期、未核验不称结论。
  personal_context_planning: 2,
  // 截图识别记账（2026-09-09 方案 §5）：视觉抽取理解单。内容与
  // scripts/eval-vision-extraction.mjs 的 PROMPT 常量同源（M0 五轮评测 24/24 定稿），
  // 外币少样本示例是精度关键，改 prompt 前先跑评测。
  // v2（2026-09-14 图片快捷指令自动记账方案 §26）：schemaVersion/paymentStatus/
  // paymentStatusOriginalText/逐笔 amountOriginalText/字段级 confidence/分类语义候选。
  // v3（2026-09-19 一图多笔）：逐笔 paymentChannel——微信支付服务通知流同图两笔
  // 渠道不同（信用卡/零钱）实证，账户需逐笔匹配；契约同步 bump UNDERSTANDING_SCHEMA_VERSION=3。
  // v4（2026-10-01 境外人民币结算）：货币红线从「图中出现外币一律拒」精确为
  // 「实付金额本身是外币才拒」——微信境外消费账单（标价日元+实付 ¥）实证被误拒；
  // 新增境外人民币结算少样本示例；护栏同步按逐笔金额原文分档（understandingContract.js）。
  // v5（2026-11-06 截图记账开放转账/红包，东林拍板一期 A 类）：图型拆分——personal_transfer
  // （与他人之间的转账/红包，记账）与收窄后的 transfer_screenshot（自己账户间挪钱，仍拒）；
  // 新增规则 14（方向判别原文/transfer 对象/待收款照记/已退回不记/分类候选/群红包/边界）；
  // 渠道写法「微信零钱/支付宝余额」（原「零钱」匹配不到微信账户）；语义大类补人情/人情来往；
  // schemaVersion 4；新增转账、红包两条少样本。契约同步 UNDERSTANDING_SCHEMA_VERSION=4。
  // v6（2026-11-07 东林真机实锤微信聊天界面转账卡被误判）：①聊天卡「先配对再清点」——
  // 同一笔转账留两张卡（发送方「已被接收」+收款方「已收款」），金额相同分属两侧只记一笔，
  // 方向看「已收款」卡在哪侧；②规则 9 补例外：聊天记录含转账/红包卡不归 unrelated
  // （线上 9 测 1 次被聊天记录规则抢跑误拒、1 次双卡重复计账）；③新增聊天双卡少样本。
  // v7（2026-12-02 用户实报两项）：①含退款凭证三分类——消费账单部分退款按净支出记（模型摘 originalAmount/refundedAmount，
  // 服务端 understandingContract 精确减法并拼「¥原付（已退¥已退）」）、全额退款不记账、独立退款到账页保留记收入；
  // ②消费名称优先级——优先取「商品」或顶部服务简称（如高德打车），无信息量再回落顶部门店名，禁抄工商主体「商户全称」和「收单机构」。
  // v8（2026-12-04 用户实报微信「零钱明细」混合列表里「转账-来自XX +500」不算收入）：
  // ①明确与他人之间的转账/红包/二维码收款一律按流向记收支（收到算 income、转出算 expense）；
  // ②payment_screenshot 覆盖混合账单明细列表（微信零钱明细/支付宝账单），逐笔收录消费与个人转账/收款，
  //   个人转账/收款笔带 transfer 对象（understandingContract 同步在 payment_screenshot 下保留）；
  // ③新增混合账单明细少样本。
  // v9（2026-12-25）：电商长标题去噪（展示名 note 压短保留辨识度，非标不硬砍）+ 独立标准物品词 canonicalItem（宁缺毋滥）+ 用户历史物品词对齐
  // v10（2026-12-28）：无关图（unrelated）补充受控枚举 unrelatedCategory（不含图片内容），定位误触/误截类型
  // v11（2026-12-30 东林实报淘宝「待发货」订单被误判 pending_order）：明确电商「待发货/等待卖家发货/待揽收/备货中/待使用/待核销/交易成功」等履约态均为已付款订单（payment_screenshot + completed），排除先用后付/货到付款/尾款待付；服务端同步加履约态原文护栏
  vision_extraction: 11,
  // 全能截图捕捉（2026-11-30 记账 + 任务待办 + 想法灵感 Schema v5；v4 2026-12-25 同步电商长标题去噪与 canonicalItem；v5 2026-12-30 同步电商待发货等已付款履约态规则）
  vision_capture: 5,
  // 购物小账明细专路（方案 A 二阶段异步拆解，2026-12-20）
  vision_line_items: 1,
  // Matter「进行中的事」对账（2026-09-11 完整实施方案 §12）：typed proposal 契约首版
  // v2（2026-09-23 Matter 计划修订）：新增 addTask 提案类型——用户表达计划外新步骤时
  // 建议加入计划（title ≤20字动作短语，一次最多 2 条，planTaskTitles 去重），恒需用户确认。
  // v3（2026-09-23）：明确动作动词（帮我订/帮我安排/帮我规划/加进计划）提出的新步骤，
  // 即使执行时间靠后也输出 addTask 提案（title 带时间限定），决定权交用户确认卡。
  matter_reconciliation: 3,
  // 目标共创（2026-09-17 完整开发计划 §2.2）：分阶段会话契约首版
  goal_workshop: 2, // v2: 目标闭环扩展（resultSource/fundSchedule/budget/constraints/reviewCadenceDays + 授权候选引用）；v1: 分阶段会话契约首版
  // 任务分步推进提案（2026-09-25 实施规格 §6.4）：proposal/clarification/cannotHelp 契约首版
  matter_execution_plan: 2,
  // 任务「帮我起个头」（2026-12-13 个人小事与破拖延助理）：draft / micro_step / need_context 三类 JSON 契约首版
  task_starter: 1,
  // 「今天减负」当日安排整理（2026-10-03 实施方案 §11）：proposal/clarification/cannotHelp 契约首版
  today_relief_plan: 1,
  // HoloAI「一个发现」两阶段（2026-10-23 实施包 05）。
  // 改 prompt 前先读 05 规格 §2/§3 的正反例——结构性禁令（不许推断因果/把他人话当本人）是验收项。
  // v2（2026-10-23 真实模型试评修复）：输出纪律补字段形状约定——counterSearch 必含
  // domains/anchorRefs/keywords（v1 漏 anchorRefs）、subjectKey 仅 ASCII（v1 模型惯用中文被
  // schema 拒）、ID 数组为字符串数组（v1 出现对象数组）；核验侧加「思考从简保 JSON 完整」
  // 配合路由 maxTokens 4096/effort=none 修 reasoning 吃满预算截断。试评证据：
  // docs/_common/plans/2026-10-23-holo-ai-discovery-implementation/试评记录/。
  // v3（2026-10-30 qwen 切换适配）：qwen3.7-flash 对括号内数量备注遵从弱——observation
  // 主题句 citations 给空数组被 schema 拒（真机 10:55 65s 502 + 试评 round-8 citations_count
  // 实锤；deepseek 无此问题、verify 侧 qwen 合格不动）。升为独立硬性规则句+空数组拒绝警告。
  discovery_candidate_v1: 6,
  discovery_verify_v1: 3,
  // v3 选题+文案填空（2026-11-08 方案 §5.2）：模型只做选择题与措辞，数字一律空位。
  discovery_topic_v1: 1,
  // v4 洞察化（2026-11-20 方案 02-B2）：画像+特征+意图→一条及格线洞察（N1-N3+D1-D4），
  // 判断句无数字，evidence 模板带 {slot} 空位由端侧回填。闸门=src/discovery/insightGate.js。
  // v2：补「平淡数据情绪化包装」反例（离线评测 04-all-bland 组实锤出伪洞察）。
  discovery_insight_v2: 2,
  // 新版「今天」每日编排（2026-12-06 共用理解底座 Phase 2）：仅输出平实自然人话与受控行动键。
  // v2（2026-12-06 今天页重做）：输出契约加 claims，把 openingLine 中的事实短句绑定到输入实体，供客户端生成依据与纠错。
  // v3（2026-12-08 通用行动依据与时间判断）：新增 eventAssessments 先定性后写作 + sourceEventID + 禁无依据天气/空闲臆测。
  today_daily_brief: 3,
};
const PROMPT_CONTRACT_APPENDICES = {
  system_prompt: [defaultPrompts._consumer_readable_answer_v1_contract],
  analysis_prompt: [defaultPrompts._consumer_readable_answer_v1_contract],
  agent_loop: [
    defaultPrompts._agent_loop_v10_contract,
    defaultPrompts._agent_loop_v11_contract,
    defaultPrompts._agent_loop_v14_contract,
    defaultPrompts._agent_loop_v15_contract,
    defaultPrompts._agent_loop_v16_contract,
    defaultPrompts._agent_loop_v22_contract,
    defaultPrompts._agent_loop_v24_contract,
    defaultPrompts._agent_loop_v25_contract,
    defaultPrompts._agent_loop_v27_contract,
  ],
  memory_insight_generation: [defaultPrompts._memory_semantic_v2_contract],
  memory_domain_extraction: [defaultPrompts._memory_domain_quality_v2_contract],
  memory_cross_domain_fusion: [defaultPrompts._memory_cross_domain_quality_v2_contract],
  intent_recognition: [
    `

[HOLO_QUERY_AGGREGATE_V23]
“最近一个月吃了多少顿麦当劳，花了多少钱，平均一顿多少钱”及同批次数/总额/平均每笔/每次/每顿→flexible_data_query；“吨”按顿。必须输出 single_action，items 仅 1 项，保留 categoryCandidate/periodLabel；不要拆成 multi_action。`,
    defaultPrompts._intent_personal_state_v24_contract,
    defaultPrompts._intent_weight_record_v36_contract,
    // §prompt-cache（2026-09-04 成本治理）：{{currentTime}} 精确到分钟，放在提示词开头
    // 会让分钟级变化打断 DeepSeek 前缀缓存（生产实测命中率仅 20%，恰好只命中人设前导段）。
    // 时间语境对意图解析（今天/今晚/相对时段换算）仍是必需的，移到全提示词最末尾：
    // 前缀（人设+模板+各契约段）日内的每次调用完全一致，只有最后 ~40 token 重编码。
    // 注意：本附录必须是 intent_recognition 的最后一个元素，任何新增契约都要排在它前面。
    `

[HOLO_INTENT_TIME_V29]
当前时间：{{todayDate}} {{currentTime}}。相对时间（今天/明天/今晚/现在等）一律以此为准。`,
  ],
  flexible_query_planner: `

[HOLO_QUERY_AGGREGATE_PLANNER_V4]
- calculation = "averageAmount" 时必须输出 averageUnit："transaction"（每笔）、"occurrence"（每次）或 "meal"（每顿）。
- 同时查询次数、总额和均价时，使用 operation = "sumAmount" + calculation = "averageAmount"，不要拆成多个查询，也不要让模型自行计算金额。
- “吨麦当劳”在“吃了多少吨/平均一顿”的上下文中按“顿”的口误理解。
- 可直接解析的 ready 计划必须输出 explanationHints: []；不要记录“吨”与“顿”的纠错说明，不要在 JSON 字符串中嵌入未转义引号。
- 示例：{"status":"ready","clarificationQuestion":null,"plan":{"domain":"finance","operation":"sumAmount","filters":{"type":"expense","amountGreaterThan":null,"amountGreaterThanOrEqual":null,"amountLessThan":null,"amountLessThanOrEqual":null,"amountEqual":null,"keywords":["麦当劳"],"excludedKeywords":[],"categoryNames":[],"startDate":"{{thirtyDaysAgoDate}}","endDate":"{{todayISODate}}","accountNames":[],"includeNote":true,"includeRemark":true,"includeTags":true,"includeCategory":true},"calculation":"averageAmount","averageUnit":"meal","sort":{"field":"date","direction":"desc"},"limit":20,"explanationHints":[]}}`,
};
const PROMPT_TYPES = Object.keys(defaultPrompts).filter((type) => !type.startsWith("_"));
const MANAGED_PROMPTS_PATH = join(dirname(fileURLToPath(import.meta.url)), "managedPrompts.json");

let managedPrompts = loadManagedPrompts();
let _db = null;

/** intents.json（单一事实源）渲染出的意图字段段与例段；defaultPrompts 骨架用 marker 引用 */
export function buildIntentSection() {
  const lines = intentsRegistry.intents.map((entry) => `- ${entry.ids.join(" / ")}：${entry.summary}`);
  return `意图字段：\n${lines.join("\n")}`;
}

export function buildIntentExamples() {
  const lines = intentsRegistry.intents.flatMap((entry) => entry.examples.map((example) => `- ${example}`));
  return `例：\n${lines.join("\n")}`;
}

export function getIntentsRegistry() {
  return intentsRegistry;
}

/** 把骨架中的 {{HOLO_INTENT_SECTION}} / {{HOLO_INTENT_EXAMPLES}} 替换为注册表渲染产物（无 marker 时原样返回） */
function renderIntentSectionMarkers(content) {
  if (!content) return content;
  return content
    .replaceAll("{{HOLO_INTENT_SECTION}}", buildIntentSection())
    .replaceAll("{{HOLO_INTENT_EXAMPLES}}", buildIntentExamples());
}

function applyPromptContract(type, content) {
  if (!content) return content;
  let normalizedContent = renderIntentSectionMarkers(content);
  if (type === "agent_loop") {
    // 锚点必须与 defaultPrompts.agent_loop 的 schema 行实际文本逐字一致；
    // v17 起 schema 行在 status 后插入了 title/narrativeSummary，旧锚点自此静默失配（replace 不生效），
    // 线上靠 iOS 模板全字段 schema + v11 契约兜底。v21 起锚点随 schema 行同步维护。
    normalizedContent = normalizedContent.replace(
      '{"status":"need_tools | need_more_analysis | final_claims","title":"string 或 null（final_claims 时给一句话标题，其余状态 null）","narrativeSummary":"string 或 null（final_claims 时给一段自然摘要，其余状态 null）","keyInsight":"string 或 null（final_claims 时给一句跨维度核心发现，≤40字，须综合至少两个维度，无真综合给 null，其余状态 null）","reasoning":"string","toolRequests":[{"id":"string","tool":"string","query":"string","parameters":{}}],',
      '{"status":"need_tools | need_more_analysis | final_claims","title":"string 或 null（final_claims 时给一句话标题，其余状态 null）","narrativeSummary":"string 或 null（final_claims 时给一段自然摘要，其余状态 null）","keyInsight":"string 或 null（final_claims 时给一句跨维度核心发现，≤40字，须综合至少两个维度，无真综合给 null，其余状态 null）","reasoning":"string","toolRequests":[{"id":"string","tool":"string","query":"string","timeRange":null,"baseline":null,"requiredMetrics":[],"parameters":{},"dynamicPlan":null,"crossDomainPlan":null}],'
    );
  }
  if (type === "memory_insight_generation") {
    normalizedContent = normalizedContent
      .replaceAll("memoryCandidate 包含 3 个字段：", "memoryCandidate 包含 4 个字段：")
      .replace(
        /(\"memoryCandidate\"\s*:\s*\{\s*)(\"semanticType\")/g,
        '$1"subjectKey": "string, 跨周期稳定主题键，如 habit:running",\n        $2'
      );
  }
  const appendices = PROMPT_CONTRACT_APPENDICES[type];
  if (!appendices) return normalizedContent;
  const normalizedAppendices = Array.isArray(appendices) ? appendices : [appendices];
  for (const appendix of normalizedAppendices) {
    if (!appendix) continue;
    const marker = appendix.match(/\[([A-Z0-9_]+)\]/)?.[0];
    if (!marker || !normalizedContent.includes(marker)) {
      normalizedContent += appendix;
    }
  }
  return normalizedContent;
}

/** 注入 SQLite 数据库连接（由 app.js 调用） */
export function setDatabase(db) {
  _db = db;
  migrateFromJson();
  syncDefaultPromptsToHistory();
}

/** 首次启动时将 managedPrompts.json 迁移到 SQLite（一次性） */
function migrateFromJson() {
  if (!_db) return;

  const count = _db.prepare('SELECT COUNT(*) as cnt FROM prompt_versions').get()?.cnt ?? 0;
  if (count > 0) return; // 已有数据，跳过迁移

  for (const [type, prompt] of Object.entries(managedPrompts)) {
    if (!PROMPT_TYPES.includes(type)) continue;
    try {
      _db.prepare(
        'INSERT INTO prompt_versions (prompt_type, version, content, source) VALUES (?, ?, ?, ?)'
      ).run(type, prompt.version, prompt.content, 'managed');
    } catch (err) {
      console.error(`[PromptRegistry] 迁移 ${type} 失败:`, err.message);
    }
  }

  if (Object.keys(managedPrompts).length > 0) {
    console.log(`[PromptRegistry] 已从 managedPrompts.json 迁移 ${Object.keys(managedPrompts).length} 个 Prompt`);
  }
}

/** 将 defaultPrompts.json 的内容登记进 SQLite 历史，确保代码侧 Prompt 变更在后台可见 */
function syncDefaultPromptsToHistory() {
  if (!_db) return;

  for (const type of PROMPT_TYPES) {
    const defaultContent = applyPromptContract(type, defaultPrompts[type]);
    if (!defaultContent) continue;

    try {
      const latest = _db.prepare(
        'SELECT version, content FROM prompt_versions WHERE prompt_type = ? ORDER BY version DESC LIMIT 1'
      ).get(type);

      if (!latest) {
        const version = PROMPT_VERSIONS[type] ?? 1;
        _db.prepare(
          'INSERT INTO prompt_versions (prompt_type, version, content, diff_from_prev, source, change_note) VALUES (?, ?, ?, ?, ?, ?)'
        ).run(
          type,
          version,
          defaultContent,
          buildDiff('', defaultContent),
          'default',
          '自动登记默认 Prompt 基线：来自 defaultPrompts.json'
        );
        continue;
      }

      const baselineVersion = PROMPT_VERSIONS[type] ?? latest.version;
      if (latest.content === defaultContent && latest.version >= baselineVersion) continue;

      // 代码侧声明的版本是最低基线；旧环境可能只记录了较早的历史版本，
      // 不能因为数据库历史较短而让线上版本号低于 PROMPT_VERSIONS。
      const version = Math.max(
        latest.version + 1,
        baselineVersion
      );
      _db.prepare(
        'INSERT INTO prompt_versions (prompt_type, version, content, diff_from_prev, source, change_note) VALUES (?, ?, ?, ?, ?, ?)'
      ).run(
        type,
        version,
        defaultContent,
        buildDiff(latest.content, defaultContent),
        'default_sync',
        '自动同步默认 Prompt 文件变更：defaultPrompts.json 已更新'
      );
      console.log(`[PromptRegistry] 已同步默认 Prompt 到历史: ${type} v${version}`);
    } catch (err) {
      console.error(`[PromptRegistry] 同步默认 Prompt ${type} 失败:`, err.message);
    }
  }
}

export function listPrompts() {
  return PROMPT_TYPES.map((type) => ({
    type,
    version: getPromptVersion(type),
    source: getPromptSource(type),
    updatedAt: getPromptUpdatedAt(type),
    contentLength: getPrompt(type)?.content.length ?? 0,
  }));
}

/** 返回所有 Prompt 的元数据（不含正文），供 iOS 判断缓存版本 */
export function listPromptMetadata() {
  return PROMPT_TYPES.map((type) => ({
    type,
    version: getPromptVersion(type),
    source: getPromptSource(type),
    updatedAt: getPromptUpdatedAt(type),
  }));
}

export function getPrompt(type) {
  if (!PROMPT_TYPES.includes(type)) {
    return null;
  }

  // 优先从 SQLite 读取最新版本
  if (_db) {
    try {
      const row = _db.prepare(
        'SELECT version, content, source, created_at, change_note FROM prompt_versions WHERE prompt_type = ? ORDER BY version DESC LIMIT 1'
      ).get(type);
      if (row) {
        return {
          type,
          version: row.version,
          source: row.source,
          updatedAt: row.created_at,
          content: row.content,
          lastChangeNote: row.change_note ?? null,
        };
      }
    } catch (err) {
      console.error('[PromptRegistry] SQLite getPrompt 失败:', err.message);
    }
  }

  // 降级到 JSON/默认
  const managedPrompt = managedPrompts[type];
  const content = applyPromptContract(type, managedPrompt?.content ?? defaultPrompts[type]);
  if (!content) return null;

  return {
    type,
    version: getPromptVersion(type),
    source: managedPrompt ? "managed" : "default",
    updatedAt: managedPrompt?.updatedAt ?? null,
    content,
    lastChangeNote: null,
  };
}

export function updatePrompt(type, content, changeNote = null) {
  if (!PROMPT_TYPES.includes(type)) {
    return null;
  }

  const previous = getPrompt(type);
  const prevContent = previous?.content ?? '';
  const version = (previous?.version ?? PROMPT_VERSIONS[type] ?? 1) + 1;

  const diffText = buildDiff(prevContent, content);

  // 存入 SQLite
  if (_db) {
    // 写入失败必须抛出（admin 分支负责兜底 redirect）——吞错会让 SQLite 停留在旧版本，
    // getPrompt 优先读 SQLite 导致返回 stale 内容且 source 错标，是「恢复默认 500≠302」flaky 的根因之一
    _db.prepare(
      'INSERT INTO prompt_versions (prompt_type, version, content, diff_from_prev, source, change_note) VALUES (?, ?, ?, ?, ?, ?)'
    ).run(type, version, content, diffText, 'managed', changeNote ?? null);
  }

  // 同步更新 JSON（兼容降级）
  const updatedAt = new Date().toISOString();
  managedPrompts = {
    ...managedPrompts,
    [type]: { type, version, content, updatedAt },
  };
  saveManagedPrompts();

  return getPrompt(type);
}

export function resetPrompt(type) {
  if (!PROMPT_TYPES.includes(type)) {
    return null;
  }

  const defaultContent = applyPromptContract(type, defaultPrompts[type]);
  if (!defaultContent) return null;

  const previous = getPrompt(type);
  const version = (previous?.version ?? PROMPT_VERSIONS[type] ?? 1) + 1;

  const diffText = buildDiff(previous?.content ?? '', defaultContent);

  // 存入 SQLite 作为 reset 版本（失败抛出，理由同 updatePrompt）
  if (_db) {
    _db.prepare(
      'INSERT INTO prompt_versions (prompt_type, version, content, diff_from_prev, source, change_note) VALUES (?, ?, ?, ?, ?, ?)'
    ).run(type, version, defaultContent, diffText, 'reset', null);
  }

  // 同步清理 JSON managed
  const { [type]: _removed, ...rest } = managedPrompts;
  managedPrompts = rest;
  saveManagedPrompts();

  return getPrompt(type);
}

/** 获取指定 Prompt 的版本历史 */
export function getPromptHistory(type) {
  if (!_db) return [];
  try {
    return _db.prepare(
      'SELECT id, prompt_type, version, diff_from_prev, source, created_at, change_note, LENGTH(content) as content_length FROM prompt_versions WHERE prompt_type = ? ORDER BY version DESC'
    ).all(type);
  } catch (err) {
    console.error('[PromptRegistry] SQLite getHistory 失败:', err.message);
    return [];
  }
}

/** 获取指定版本的内容 */
export function getPromptVersionEntry(type, version) {
  if (!_db) return null;
  try {
    return _db.prepare(
      'SELECT * FROM prompt_versions WHERE prompt_type = ? AND version = ?'
    ).get(type, version);
  } catch (err) {
    console.error('[PromptRegistry] SQLite getVersion 失败:', err.message);
    return null;
  }
}

/** 回滚到指定版本 — 将目标版本内容作为新版本写入 */
export function rollbackPrompt(type, targetVersion) {
  if (!PROMPT_TYPES.includes(type)) return null;

  const target = getPromptVersionEntry(type, targetVersion);
  if (!target) return null;

  return updatePrompt(type, target.content);
}

function getPromptSource(type) {
  if (_db) {
    try {
      const row = _db.prepare(
        'SELECT source FROM prompt_versions WHERE prompt_type = ? ORDER BY version DESC LIMIT 1'
      ).get(type);
      if (row) return row.source;
    } catch { /* fall through */ }
  }
  return managedPrompts[type] ? "managed" : "default";
}

function getPromptUpdatedAt(type) {
  if (_db) {
    try {
      const row = _db.prepare(
        'SELECT created_at FROM prompt_versions WHERE prompt_type = ? ORDER BY version DESC LIMIT 1'
      ).get(type);
      if (row) return row.created_at;
    } catch { /* fall through */ }
  }
  return managedPrompts[type]?.updatedAt ?? null;
}

function getPromptVersion(type) {
  if (_db) {
    try {
      const row = _db.prepare(
        'SELECT version FROM prompt_versions WHERE prompt_type = ? ORDER BY version DESC LIMIT 1'
      ).get(type);
      if (row) return row.version;
    } catch { /* fall through */ }
  }
  return managedPrompts[type]?.version ?? PROMPT_VERSIONS[type] ?? 1;
}

function buildDiff(prevContent, nextContent) {
  const diffParts = Diff.diffLines(prevContent, nextContent);
  return diffParts
    .map((part) => {
      const prefix = part.added ? '+' : part.removed ? '-' : ' ';
      return part.value.split('\n').map((line) => `${prefix}${line}`).join('\n');
    })
    .join('\n');
}

function loadManagedPrompts() {
  if (!existsSync(MANAGED_PROMPTS_PATH)) {
    return {};
  }

  try {
    return JSON.parse(readFileSync(MANAGED_PROMPTS_PATH, "utf8"));
  } catch {
    return {};
  }
}

function saveManagedPrompts() {
  if (Object.keys(managedPrompts).length === 0) {
    try {
      if (existsSync(MANAGED_PROMPTS_PATH)) {
        unlinkSync(MANAGED_PROMPTS_PATH);
      }
    } catch (err) {
      // 并行测试/多进程下的 ENOENT 竞态不值得炸掉调用方；写侧真正的失败由原子 rename 兜底
      console.error('[PromptRegistry] unlink managedPrompts.json 失败:', err.message);
    }
    return;
  }

  // 原子写（带 PID 的临时文件 + rename）：node --test 并行跑多个测试文件时共享此文件，
  // 非原子写在竞争下会留下半写 JSON，被 loadManagedPrompts 静默吞成 {}（内容丢失）；
  // 临时文件带 PID 避免两个进程 rename 同一个 tmp 时互相 ENOENT
  const tmpPath = `${MANAGED_PROMPTS_PATH}.${process.pid}.tmp`;
  writeFileSync(tmpPath, `${JSON.stringify(managedPrompts, null, 2)}\n`);
  renameSync(tmpPath, MANAGED_PROMPTS_PATH);
}
