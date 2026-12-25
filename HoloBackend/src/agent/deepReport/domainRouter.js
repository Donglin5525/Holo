// 深度分析智能定域路由器（2026-12-18）：
// 在创建任务阶段用轻量模型先读懂用户原话，确定本次只需查询哪些领域数据，
// 手机端据此按需打包、云端据此按需计算事实与图表。
// - 明确单域 → mode="single"（仅读该 1 域，不触发跨域同变）
// - 定向跨域 / 归因探究 → mode="multi"（读最相关的 2-3 域，开启跨域同变）
// - 泛问 / 整体复盘 / 拿不准 → mode="all"（放宽到全域，绝不漏答）
// - 超时 / 异常 / 非法输出 → 安全回退 fallbackDomainScope，永不阻塞任务启动。

export const ALL_ANALYSIS_DOMAINS = Object.freeze([
  "finance",
  "habit",
  "health",
  "task",
  "thought",
  "goal",
]);

export const DOMAIN_LABELS = Object.freeze({
  finance: "消费与收支",
  habit: "习惯打卡",
  health: "健康与睡眠",
  task: "任务与待办",
  thought: "想法与记录",
  goal: "目标进度",
});

const VALID_DOMAIN_SET = new Set(ALL_ANALYSIS_DOMAINS);

const ROUTER_SYSTEM_PROMPT = `你是 HoloAI 的深度分析数据范围路由器。你的任务是读懂用户的问题（以及可选的追问背景），决定本次分析需要读取用户的哪些生活数据领域。

可选领域（只能从这 6 个英文标识中选择）：
- finance：消费、支出、收入、账单、花钱、餐饮/外卖/购物、大额小额、预算、省钱、财务项目、退款、固定支出
- habit：习惯、打卡、坚持、戒断、中断与恢复、运动/阅读/冥想等习惯记录
- health：睡眠、作息、入睡时间、熬夜、步数、体征、心率、体重、身体恢复与疲劳
- task：任务、待办、完成率、拖延、工作/加班安排、截止时间、日程事项
- thought：想法、随想、日记、反思、反复出现的情绪/主题/纠结
- goal：目标进度、里程碑、计划达成、目标停滞、言行重心校准

判断规则（严格遵守）：
1. 以用户「实际问题」为最高依据。如果附带了场景提示，它只是弱参考——用户改写问句后，一律按实际问题判断。
2. 三档范围：
   - single（明确单域）：问题只围绕单一领域的事实、结构、趋势、对比或建议（如「最近钱花哪了？大额还是小额」「最近睡眠规律吗」「哪项习惯断了」「最近完成了哪些任务」），只选该 1 个领域，includeCrossDomain=false。
   - multi（定向跨域）：问题明确提及多个领域，或追问某现象的跨生活原因（如「最近总点外卖是不是加班太累」→ finance+task+health；「花钱多是不是和睡不好、压力大有关」→ finance+health+thought），选最相关的 2~3 个领域，includeCrossDomain=true。
   - all（全域）：问题宽泛（如「最近过得怎么样」「帮我复盘这个月」「生活体检」「重心校准」「状态不对劲」）或拿不准时需要综合全局，选全部 6 个领域，includeCrossDomain=true。拿不准时宁可放宽到 all，不要漏查。
3. 追问场景：如果提供了「上一份报告背景」，且当前问题很短或含代词（如「那这几个大头怎么省」「和上个月比呢」），继承上一份报告的领域；如果追问引入了新领域（如「那我这周睡眠受影响了吗」），合并新领域。

只输出 JSON，不要输出任何其他文字：
{"mode":"single|multi|all","domains":["finance"],"includeCrossDomain":false,"reason":"15字以内简短理由"}`;

const DOMAIN_KEYWORD_RULES = [
  {
    domain: "finance",
    pattern: /财务|消费|花钱|钱花|钱主要花|花在哪|花销|花费|开销|支出|收入|账单|记账|大额|小额|省钱|攒钱|预算|房租|退款|买单|外卖|餐饮|购物|网购|转账|金额|多少钱|花了多少/,
  },
  {
    domain: "habit",
    pattern: /习惯|打卡|坚持|中断|复盘习惯|戒烟|冥想|早起打卡|连续天数/,
  },
  {
    domain: "health",
    pattern: /睡眠|睡觉|入睡|熬夜|早睡|作息|失眠|深睡|步数|健康|体征|心率|体重|精力|太累|疲劳/,
  },
  {
    domain: "task",
    pattern: /任务|待办|截止|ddl|拖延|效率|完成了哪些|未完成|加班|日程|待处理|优先级/i,
  },
  {
    domain: "thought",
    pattern: /想法|随想|日记|笔记|情绪|焦虑|压力|纠结|反复记下|主题|心态/,
  },
  {
    domain: "goal",
    pattern: /目标|里程碑|重心校准|言行|停滞|达成|进度/,
  },
];

const BROAD_ALL_PATTERN = /整体|全面|全方位|全景|生活体检|最近怎么样|过得怎么样|这个月怎么样|复盘一下|总结一下|状态怎么样|重心校准|嘴上立的目标|一起看看/;
const CROSS_CAUSAL_PATTERN = /为什么.*总是|是不是因为|什么原因导致|有什么关系|一起发生|相互影响|联动|关联/;

function parseJSONLoose(text) {
  const cleaned = String(text ?? "")
    .trim()
    .replace(/^```(?:json)?\s*/i, "")
    .replace(/\s*```$/i, "")
    .trim();
  try {
    return JSON.parse(cleaned);
  } catch {
    const start = cleaned.indexOf("{");
    const end = cleaned.lastIndexOf("}");
    if (start >= 0 && end > start) {
      try {
        return JSON.parse(cleaned.slice(start, end + 1));
      } catch {
        return null;
      }
    }
    return null;
  }
}

/** 归一化为合法且自洽的 DomainScope；非法输入返回 null */
export function normalizeDomainScope(raw, { source = "llm" } = {}) {
  if (!raw || typeof raw !== "object") return null;
  const rawDomains = Array.isArray(raw.domains) ? raw.domains : [];
  const unique = [];
  for (const item of rawDomains) {
    if (typeof item !== "string") continue;
    const key = item.trim().toLowerCase();
    if (VALID_DOMAIN_SET.has(key) && !unique.includes(key)) {
      unique.push(key);
    }
  }
  const rawMode = typeof raw.mode === "string" ? raw.mode.trim().toLowerCase() : "";
  if (rawMode === "all" || unique.length >= ALL_ANALYSIS_DOMAINS.length) {
    return {
      mode: "all",
      domains: [...ALL_ANALYSIS_DOMAINS],
      includeCrossDomain: true,
      source,
      reason: typeof raw.reason === "string" ? raw.reason.trim().slice(0, 80) : "综合全生活记录分析",
    };
  }
  if (unique.length === 0) return null;
  if (unique.length === 1) {
    return {
      mode: "single",
      domains: unique,
      includeCrossDomain: false,
      source,
      reason: typeof raw.reason === "string" && raw.reason.trim()
        ? raw.reason.trim().slice(0, 80)
        : `聚焦${DOMAIN_LABELS[unique[0]] ?? unique[0]}分析`,
    };
  }
  return {
    mode: "multi",
    domains: unique,
    includeCrossDomain: raw.includeCrossDomain !== false,
    source,
    reason: typeof raw.reason === "string" && raw.reason.trim()
      ? raw.reason.trim().slice(0, 80)
      : `联合分析${unique.map((d) => DOMAIN_LABELS[d] ?? d).join("与")}`,
  };
}

/** 兜底定域（模型超时/异常/mock 环境）：明确单域可窄取，泛问或拿不准一律默认放宽到全域 */
export function fallbackDomainScope({ question = "", scenarioId = null, parentReportBrief = null } = {}) {
  const q = String(question ?? "").trim();
  const parent = String(parentReportBrief ?? "").trim();

  if (!q || BROAD_ALL_PATTERN.test(q)) {
    return {
      mode: "all",
      domains: [...ALL_ANALYSIS_DOMAINS],
      includeCrossDomain: true,
      source: "fallback",
      reason: "综合全生活记录分析",
    };
  }

  const matched = DOMAIN_KEYWORD_RULES
    .filter((rule) => rule.pattern.test(q))
    .map((rule) => rule.domain);

  if (matched.length === 1 && !CROSS_CAUSAL_PATTERN.test(q)) {
    const only = matched[0];
    return {
      mode: "single",
      domains: [only],
      includeCrossDomain: false,
      source: "fallback",
      reason: `聚焦${DOMAIN_LABELS[only]}分析`,
    };
  }

  if (matched.length >= 2 && matched.length < ALL_ANALYSIS_DOMAINS.length) {
    return {
      mode: "multi",
      domains: matched,
      includeCrossDomain: true,
      source: "fallback",
      reason: `联合分析${matched.map((d) => DOMAIN_LABELS[d]).join("与")}`,
    };
  }

  // 追问场景下问句本身无明显领域词时，尝试从上一份报告摘要继承单一领域
  if (matched.length === 0 && parent) {
    const parentMatched = DOMAIN_KEYWORD_RULES
      .filter((rule) => rule.pattern.test(parent))
      .map((rule) => rule.domain);
    if (parentMatched.length === 1 && !CROSS_CAUSAL_PATTERN.test(q)) {
      const only = parentMatched[0];
      return {
        mode: "single",
        domains: [only],
        includeCrossDomain: false,
        source: "fallback",
        reason: `延续上轮${DOMAIN_LABELS[only]}分析`,
      };
    }
  }

  // 拿不准一律默认放宽到全域（2026-12-18 东林拍板）
  return {
    mode: "all",
    domains: [...ALL_ANALYSIS_DOMAINS],
    includeCrossDomain: true,
    source: "fallback",
    reason: scenarioId === "crossDomain" ? "全生活综合体检" : "默认综合全生活记录分析",
  };
}

/**
 * 轻量 AI 定域：在严格超时内调用轻量模型判断所需领域；任何失败/超时平滑回退 fallback。
 */
export async function classifyDomainScope({
  question,
  scenarioId = null,
  parentReportBrief = null,
  callModel = null,
  timeoutMs = 3500,
  log = () => {},
}) {
  const fallback = fallbackDomainScope({ question, scenarioId, parentReportBrief });
  if (typeof callModel !== "function") {
    return fallback;
  }

  const userLines = [`用户问题：${String(question ?? "").trim()}`];
  if (typeof scenarioId === "string" && scenarioId.trim()) {
    userLines.push(`入口场景（弱参考，用户问题优先）：${scenarioId.trim()}`);
  }
  if (typeof parentReportBrief === "string" && parentReportBrief.trim()) {
    userLines.push(`上一份报告背景（追问参考）：${parentReportBrief.trim().slice(0, 600)}`);
  }

  const messages = [
    { role: "system", content: ROUTER_SYSTEM_PROMPT },
    { role: "user", content: userLines.join("\n") },
  ];

  let timer = null;
  try {
    const rawText = await Promise.race([
      callModel(messages, { timeoutMs }),
      new Promise((_, reject) => {
        timer = setTimeout(() => reject(new Error("DOMAIN_ROUTER_TIMEOUT")), timeoutMs);
      }),
    ]);
    const parsed = parseJSONLoose(rawText);
    const normalized = normalizeDomainScope(parsed, { source: "llm" });
    if (normalized) return normalized;
    log("定域路由器输出无法解析，回退兜底策略");
    return fallback;
  } catch (error) {
    log(`定域路由器异常，回退兜底策略: ${error?.message ?? error}`);
    return fallback;
  } finally {
    if (timer) clearTimeout(timer);
  }
}
