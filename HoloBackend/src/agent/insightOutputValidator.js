// 周期回放（period_replay）输出的基础校验。
//
// 为什么服务端也要校验：流/任务「成功」即提交额度，而 iOS 解析器在事后才判断内容可不可用，
// 一旦模型吐了坏 JSON，用户就是「额度已扣、拿到失败」（2026-12-04 洞察可信度方案 M1）。
//
// 与 iOS MemoryInsightPayload 的必填字段及枚举同步。省略空数组的旧输出在此补齐，
// 证据、正文和卡片类型均不能猜测，格式错误走已有的单次修复和额度释放路径。
// 取 JSON 的三层降级与 iOS 一致：原文 → ```json 代码块 → 首个 { 到最后一个 }。

import { flagSentenceNumbers, extractStats, extractCountedStats, splitClausesSafe, inferMoneyRole, extractMoneyMentions } from "./deepReport/numberCheck.js";

export const INSIGHT_SUMMARY_MAX_CHARS = 240;
export const INSIGHT_CARDS_MIN = 1;
export const INSIGHT_CARDS_MAX = 8;

function extractCodeBlock(text) {
  const open = text.indexOf("```json");
  if (open < 0) return null;
  const after = text.slice(open + "```json".length);
  const close = after.indexOf("```");
  if (close < 0) return null;
  return after.slice(0, close).trim();
}

function extractFirstBraces(text) {
  const start = text.indexOf("{");
  const end = text.lastIndexOf("}");
  if (start < 0 || end < start) return null;
  return text.slice(start, end + 1);
}

function parseCandidates(raw) {
  const candidates = [raw];
  const block = extractCodeBlock(raw);
  if (block && block !== raw) candidates.push(block);
  const braces = extractFirstBraces(raw);
  if (braces && !candidates.includes(braces)) candidates.push(braces);
  return candidates;
}

function tryParseObject(text) {
  try {
    const value = JSON.parse(text.trim());
    return value && typeof value === "object" && !Array.isArray(value) ? value : null;
  } catch {
    return null;
  }
}

/** 输出不合格的细分字段组（受控枚举，进日志/事件；不含任何模型原文） */
export const INSIGHT_SCHEMA_DETAILS = Object.freeze([
  "title", "summary", "summary_too_long", "suggested_questions", "used_memory_ids", "cards_count",
  "card_required", "card_type", "card_evidence", "card_severity", "card_hint", "card_memory_candidate",
  "card_dup_id", "health_hint_conflict", "health_without_context", "card_leaked_internal_field",
  "fabricated_number", "unsafe_causal_or_medical",
]);

/** 修复指令只按白名单原因生成，不回填模型原文 */
const REPAIR_INSTRUCTIONS = Object.freeze({
  empty: "上一次输出为空。请只输出一个 JSON 对象，不要输出任何其他文字。",
  invalid_json: "上一次输出不是合法 JSON。只输出一个 JSON 对象：不要注释、不要尾逗号、不要省略号、不要对象以外的文字。",
  title: "顶层 title 必须是非空字符串。",
  summary: "顶层 summary 必须是非空字符串。",
  summary_too_long: "顶层 summary 不得超过 240 字。",
  suggested_questions: "suggestedQuestions 必须是字符串数组（可为空数组）。",
  used_memory_ids: "usedMemoryIDs 必须是字符串数组。",
  cards_count: "cards 必须是数组，数量 1 到 8 张。",
  card_required: "每张卡必须有非空字符串 id、title、body。",
  card_type: '每张卡的 type 只能取 habit / finance / task / thought / milestone / cross_domain / overview / anomaly。健康汇总卡用 type=overview 并把 moduleHint 设为 "health"，不要输出 type=health。',
  card_evidence: "evidence 必须是数组，每一项都有非空字符串 id 与 label；不得输出 matchedSourceId。",
  card_severity: "anomalySeverity 只能是 info / warning / critical 或省略。",
  card_hint: "suggestedQuestion、moduleHint、patternType 只能是字符串或省略。",
  card_memory_candidate: "memoryCandidate 若输出，subjectKey / semanticType / displaySummary / aiUseSummary 必须都是非空字符串，否则整项省略。",
  card_dup_id: "cards 之间的 id 不得重复。",
  health_hint_conflict: 'type=health 的卡片 moduleHint 只能是 "health" 或省略。',
  health_without_context: "素材中没有可用的健康数据，不要生成任何健康相关的卡片，也不要在 summary 里提健康。",
  card_leaked_internal_field: "卡片标题、正文与 evidence.label 必须使用自然中文表述，严禁出现 dataAvailability、partiallyAvailable、recordedDayCount、workoutSessionCount 等 JSON 英文字段名或英文枚举值。",
  fabricated_number: "summary 或卡片正文中出现了素材中不存在的数字。请只引用输入素材里真实存在的数字，或去掉未核实的数字改用客观定性描述。",
  unsafe_causal_or_medical: "严禁使用「直接导致」「必然引起」「确诊」「抑郁症」「焦虑症」等强因果或医疗诊断断言，请改为客观并列观察。",
});

/** 可进入一次受控修复的原因；其余（上游失败等）不修复 */
export function insightRepairInstruction(verdict) {
  if (!verdict || verdict.ok) return null;
  if (verdict.reason === "empty" || verdict.reason === "invalid_json") return REPAIR_INSTRUCTIONS[verdict.reason];
  if (verdict.reason === "invalid_schema") return REPAIR_INSTRUCTIONS[verdict.detail] ?? null;
  return null;
}

/**
 * 健康卡线上规范化：提示词允许并要求 health 卡，但已发版的客户端只认 8 类卡型，
 * 直接把 health 加入白名单会造成「额度已扣、客户端整份解析失败」。
 * 做法 = 在返回前转换成客户端本来就支持的 overview + moduleHint=health：
 * - 保留 id / 标题 / 正文 / 证据（含 sourceType=healthSummary）与 suggestedQuestion；
 * - 健康卡的 moduleHint 只能是 health 或省略，其余视为冲突拒绝（不猜测归属）；
 * - 丢弃 memoryCandidate：已发版客户端的长期记忆准入不含健康域，不得借转换扩大准入；
 *   已写成 overview + moduleHint=health（或带 healthSummary 证据）的卡走同一规则。
 */
/**
 * 健康素材是否可用。dataAvailability 的真实线上形态是 iOS 手写 Codable 的对象
 * { kind: "fullyAvailable" | "partiallyAvailable" | "notAvailable", … }；历史/简化输入可能是裸字符串。
 * 只认 fullyAvailable / partiallyAvailable；对象缺失、空对象、未知取值一律按「不可用」处理（不默认有数据）。
 */
export function healthDataAvailable(health) {
  if (!health || typeof health !== "object") return false;
  const raw = health.dataAvailability;
  const kind = raw && typeof raw === "object" ? raw.kind : raw;
  if (kind !== "fullyAvailable" && kind !== "partiallyAvailable") return false;
  // 兜底防线（2026-12-25 生产事故）：老客户端可能因 0 次运动占位把全空健康误报为 partiallyAvailable。
  // 如果健康对象里带了任何具体数值字段，必须至少有一项真实 > 0 才算有健康数据。
  const numericFields = [
    "sleepDurationHours",
    "stepCount",
    "standHours",
    "workoutMinutes",
    "workoutSessionCount",
    "activeMinutesPerDay",
    "activeEnergyKcalPerDay",
    "distanceKmPerDay",
  ];
  const hasAnyMetricKey = numericFields.some((key) => key in health);
  if (!hasAnyMetricKey) return true;
  return numericFields.some((key) => typeof health[key] === "number" && Number.isFinite(health[key]) && health[key] > 0);
}

/**
 * 一张卡是否带有「明确健康信号」：moduleHint=health，或证据带 sourceType=healthSummary。
 * （type=health 的历史写法另行识别。）带健康信号的卡受健康素材可用性与记忆准入约束。
 */
function carriesHealthSignal(card) {
  if (!card || typeof card !== "object") return false;
  if (card.moduleHint === "health") return true;
  return Array.isArray(card.evidence) && card.evidence.some((item) => item?.sourceType === "healthSummary");
}

/** 线上合法卡型 = 已发版客户端认识的 8 类；health 是 v12 之前模板的历史写法，只用于兼容转换 */
const LEGACY_HEALTH_CARD_TYPE = "health";

/**
 * 健康相关的规范化（在原始类型校验之后执行，传入的每张卡 type 都已在 cardTypes 内或是历史 health）：
 * 1) 任何带健康信号的卡，素材不可用时按编造拒绝（含 moduleHint=health 与 healthSummary 证据两种表达）；
 * 2) 只有历史 type=health 需要转换成 overview + moduleHint=health（旧版解析器不认 health）；
 * 3) 其余合法卡型（anomaly / cross_domain / habit …）即使引用健康证据也**保留原卡型**——
 *    客户端对它们用不同图标、配色与重排分支，改写成 overview 会改变呈现；
 * 4) 带健康信号的卡不携带 memoryCandidate：已发版客户端的长期记忆准入不含健康域。
 */
function normalizeHealthCards(payload, healthAvailable) {
  if (!Array.isArray(payload.cards)) return null;
  const cards = [];
  for (const card of payload.cards) {
    const isLegacyHealth = card.type === LEGACY_HEALTH_CARD_TYPE;
    const healthSignal = carriesHealthSignal(card);
    if (!isLegacyHealth && !healthSignal) {
      cards.push(card);
      continue;
    }
    // 素材里没有可用健康数据时的健康内容只能是编造：不采信、不放大健康数据范围
    if (!healthAvailable) return "health_without_context";
    const { memoryCandidate: _dropped, ...rest } = card;
    if (isLegacyHealth) {
      if (card.moduleHint != null && card.moduleHint !== "health") return "health_hint_conflict";
      cards.push({ ...rest, type: "overview", moduleHint: "health" });
      continue;
    }
    // 健康概览缺归属时补齐；其他卡型原样保留（只去掉记忆候选）
    cards.push(card.type === "overview" && card.moduleHint == null ? { ...rest, moduleHint: "health" } : rest);
  }
  payload.cards = cards;
  return null;
}

// 2026-12-27 全局可信度统一改造：无健康数据时的全文健康断言拦截（精准防误杀想法卡提及他人）+ 强因果/医疗词拦截
const IMPLICIT_HEALTH_CLAIM_RE = /(?:日均睡眠|睡眠时长|睡眠不足|睡眠质量|只?睡了\s*\d|深睡|浅睡|走了\s*\d+\s*步|日均步数|静息心率|HRV|体脂率|体重\s*\d|你的?失眠|连续\s*\d+\s*[天晚].*睡)/;
const UNSAFE_CAUSAL_MEDICAL_RE = /(?:直接导致|必然导致|间接导致|必然引起|确诊为|抑郁症|焦虑症|建议就医)/;

const METADATA_KEYS = new Set([
  "schemaVersion", "version", "protocolVersion", "periodType", "kind",
  "recordedDayCount", "totalDayCount", "missingDayCount",
]);

/** 从周期回放的原始用户素材（JSON 对象或字符串）中递归提取业务统计数字与指标角色约束，构建数字白名单 */
export function extractAllowedNumbersFromMaterial(rawMaterial) {
  let obj = rawMaterial;
  if (typeof rawMaterial === "string") {
    try { obj = JSON.parse(rawMaterial); } catch { obj = rawMaterial; }
  }
  const whitelist = [];
  const seen = new Set();
  const roleConstraints = {
    taskCompleted: new Set(),
    taskTotal: new Set(),
    taskOverdue: new Set(),
    taskPending: new Set(),
    taskCompletionRatePct: new Set(),
    habitCompletionRatePct: new Set(),
    financeNet: new Set(),
    financeGross: new Set(),
    financeRefund: new Set(),
  };
  const normalizeRatePct = (v) => (v > 0 && v <= 1 ? Math.round(v * 1000) / 10 : Math.round(v * 10) / 10);
  const addNum = (v, counted = false) => {
    if (typeof v !== "number" || !Number.isFinite(v)) return;
    const key = `${counted ? "c:" : ""}${v.toFixed(2)}`;
    if (!seen.has(key)) {
      seen.add(key);
      whitelist.push(counted ? { value: v, counted: true } : { value: v, counted: false });
    }
    // 同时登记整数/百分比换算形态，避免 0.85 ↔ 85% 误杀
    if (!counted && v > 0 && v <= 1) {
      const pct = Math.round(v * 1000) / 10;
      const pk = `p:${pct.toFixed(2)}`;
      if (!seen.has(pk)) { seen.add(pk); whitelist.push({ value: pct, counted: false }); }
    }
  };
  const collectRoleValue = (sectionHint, key, val) => {
    if (typeof val !== "number" || !Number.isFinite(val)) return;
    const sec = String(sectionHint ?? "").toLowerCase();
    const k = String(key ?? "").toLowerCase();
    if (sec.includes("task") || k.includes("task")) {
      if (k === "completed" || k === "completedcount" || k === "completedtasks" || k === "donecount") {
        roleConstraints.taskCompleted.add(val);
      } else if (k === "total" || k === "totalcount" || k === "totaltasks" || k === "allcount") {
        roleConstraints.taskTotal.add(val);
      } else if (k === "overdue" || k === "overduecount" || k === "overduetasks") {
        roleConstraints.taskOverdue.add(val);
      } else if (k === "pending" || k === "pendingcount" || k === "remainingcount" || k === "incompletecount") {
        roleConstraints.taskPending.add(val);
      } else if (k === "completionrate" || k === "rate" || k === "taskcompletionrate") {
        roleConstraints.taskCompletionRatePct.add(normalizeRatePct(val));
      }
    }
    if (sec.includes("habit") || k.includes("habit")) {
      if (k === "completionrate" || k === "rate" || k === "habitcompletionrate" || k === "adherencerate") {
        roleConstraints.habitCompletionRatePct.add(normalizeRatePct(val));
      }
    }
    if (sec.includes("finance") || k.includes("expense") || k.includes("refund") || k.includes("gross") || k.includes("net")) {
      if (k === "netexpense" || k === "totalexpense" || k === "actualexpense" || k === "netamount") {
        roleConstraints.financeNet.add(Math.round(val * 100) / 100);
      } else if (k === "grossexpense" || k === "grossamount" || k === "originalexpense") {
        roleConstraints.financeGross.add(Math.round(val * 100) / 100);
      } else if (k === "refunded" || k === "refundedtotal" || k === "totalrefund" || k === "refundamount") {
        roleConstraints.financeRefund.add(Math.round(val * 100) / 100);
      }
    }
  };
  const visit = (node, sectionHint = "") => {
    if (node == null) return;
    if (typeof node === "number") {
      addNum(node, false);
      if (node > 0) addNum(node, true);
      return;
    }
    if (typeof node === "string") {
      for (const s of extractStats(node, { decimals: true })) addNum(s.value, false);
      for (const s of extractCountedStats(node)) addNum(s.value, true);
      return;
    }
    if (Array.isArray(node)) {
      for (const item of node) visit(item, sectionHint);
      return;
    }
    if (typeof node === "object") {
      // 确定性派生任务完成率与未完成数（若素材同时给出 completed 与 total）
      if (String(sectionHint).toLowerCase().includes("task")) {
        const comp = typeof node.completed === "number" ? node.completed : (typeof node.completedCount === "number" ? node.completedCount : null);
        const tot = typeof node.total === "number" ? node.total : (typeof node.totalCount === "number" ? node.totalCount : null);
        if (comp != null && tot != null && tot > 0) {
          const derivedPct = Math.round((comp / tot) * 1000) / 10;
          roleConstraints.taskCompletionRatePct.add(derivedPct);
          addNum(derivedPct, false);
          const remaining = tot - comp;
          if (remaining >= 0) {
            roleConstraints.taskPending.add(remaining);
            addNum(remaining, true);
          }
        }
      }
      for (const [k, val] of Object.entries(node)) {
        if (METADATA_KEYS.has(k)) continue;
        collectRoleValue(sectionHint, k, val);
        const nextHint = /^(?:tasks?|finance|habits?|health|goals?|thoughts?)$/i.test(k) ? k : sectionHint;
        visit(val, nextHint);
      }
    }
  };
  visit(obj, "");
  Object.defineProperty(whitelist, "roleConstraints", {
    value: {
      taskCompleted: [...roleConstraints.taskCompleted],
      taskTotal: [...roleConstraints.taskTotal],
      taskOverdue: [...roleConstraints.taskOverdue],
      taskPending: [...roleConstraints.taskPending],
      taskCompletionRatePct: [...roleConstraints.taskCompletionRatePct],
      habitCompletionRatePct: [...roleConstraints.habitCompletionRatePct],
      financeNet: [...roleConstraints.financeNet],
      financeGross: [...roleConstraints.financeGross],
      financeRefund: [...roleConstraints.financeRefund],
    },
    enumerable: false,
    configurable: true,
  });
  return whitelist;
}

const numInSet = (val, arr, tol = 0.005) => Array.isArray(arr) && arr.some((x) => Math.abs(Number(x) - Number(val)) <= tol);

const CN_FRACTION_PCT = {
  "一半": 50,
  "二分之一": 50,
  "三分之一": 33.33,
  "三分之二": 66.67,
  "四分之一": 25,
  "四分之三": 75,
  "五分之一": 20,
  "五分之二": 40,
  "五分之三": 60,
  "五分之四": 80,
};

/**
 * 周期回放指标不变量核验（12A P0-2/P0-3）：
 * - 任务状态不变量：remaining > 0 时拦截「全部做完/无一遗漏/待办已清零/均已完成」，保护正确否定（如「没有全部完成」「仍有任务待办」）；
 * - 剩余数与比较方向不变量：拦截「仅剩 1 项未完成」（当剩余 3 项）、「完成的比未完成的少」（当 7 > 3）；
 * - 中文分数不变量：放行「还有四分之一的任务没做完」，拦截「只有四分之一的任务完成了」；
 * - 多指标并行「分别」与跨域完成率隔离：拦截「任务和习惯的完成率分别是 25% 和 75%」「任务中完成的占 75%」「习惯达成率为 62.5%」；
 * - 财务角色不变量：支持千分位与净额默认原则。
 */
function checkInsightRoleConsistency(text, rc) {
  if (!rc) return false;
  const sentences = String(text).split(/[。！？!?\n]/).map((s) => s.trim()).filter(Boolean);
  for (const sentence of sentences) {
    const clauses = splitClausesSafe(sentence);
    for (const clause of clauses) {
      const isNegated = /(?:没有全部|未全部|并未全部|不是全部|还没全部|没有都|并非全部|没做完|未完成)/.test(clause);

      // 0) 多指标并行配对（「任务和习惯的完成率分别是 25% 和 75%」）
      if (rc.taskCompletionRatePct?.length > 0 && rc.habitCompletionRatePct?.length > 0 && /分别/.test(clause)) {
        const taskIdx = clause.indexOf("任务");
        const habitIdx = clause.indexOf("习惯");
        const pcts = [...clause.matchAll(/(\d+(?:\.\d+)?)\s*%/g)].map((m) => Number(m[1]));
        if (taskIdx >= 0 && habitIdx >= 0 && pcts.length >= 2) {
          const [firstSet, secondSet] = taskIdx < habitIdx
            ? [rc.taskCompletionRatePct, rc.habitCompletionRatePct]
            : [rc.habitCompletionRatePct, rc.taskCompletionRatePct];
          if (!numInSet(pcts[0], firstSet, 0.25) || !numInSet(pcts[1], secondSet, 0.25)) {
            return true;
          }
        }
      }

      // 1) 任务完成数（主动、被动、定语、英文）
      if (rc.taskCompleted.length > 0) {
        for (const m of clause.matchAll(/(?:完成了?|达成(?:了)?|做完了?)\s*(\d+)\s*(?:项|个|条|件)(?:\s*任务)?/g)) {
          if (!numInSet(Number(m[1]), rc.taskCompleted, 0.001)) return true;
        }
        for (const m of clause.matchAll(/(?:已完成的?任务(?:有|为|共|共?计|达到)?\s*(\d+)\s*(?:项|个|条|件)|(\d+)\s*(?:项|个|条|件)\s*已完成的?任务)/g)) {
          const n = Number(m[1] ?? m[2]);
          if (!numInSet(n, rc.taskCompleted, 0.001)) return true;
        }
        for (const m of clause.matchAll(/\b(?:completed\s+(\d+)\s+tasks?|(\d+)\s+tasks?\s+completed)\b/gi)) {
          const n = Number(m[1] ?? m[2]);
          if (!numInSet(n, rc.taskCompleted, 0.001)) return true;
        }
      }
      // 2) 任务总数与剩余数
      if (rc.taskTotal.length > 0) {
        for (const m of clause.matchAll(/(?:共有?|总计|一共|总共|全部)\s*(\d+)\s*(?:项|个|条|件)\s*任务/g)) {
          if (!numInSet(Number(m[1]), rc.taskTotal, 0.001)) return true;
        }
      }
      if (rc.taskPending?.length > 0) {
        for (const m of clause.matchAll(/(?:仅剩|还剩|还有|剩余)\s*(\d+)\s*(?:项|个|条|件)(?:\s*(?:未完成|没做完|待办|任务))?/g)) {
          if (!numInSet(Number(m[1]), rc.taskPending, 0.001)) return true;
        }
      }
      // 3) 任务状态、比较方向与中文分数不变量
      if (rc.taskCompleted.length > 0 && rc.taskTotal.length > 0) {
        const comp = rc.taskCompleted[0];
        const tot = rc.taskTotal[0];
        const rem = tot - comp;
        const hasIncomplete = rem > 0;
        if (hasIncomplete && !isNegated) {
          if (/(?:(?:全部|所有|整[周月年]的?)\s*(?:\d+\s*(?:项|个|条|件)\s*)?任务\s*(?:均|都|全部|全都|悉数)?\s*已?(?:完成|做完)|任务\s*(?:均|都|全部|全都|悉数)\s*已?(?:完成|做完)|(?:均|都|全部|全都)\s*已?(?:完成|做完).*任务|无一遗漏|全部做完|待办已清零|任务已清零|待办清空|\ball\s+(?:\d+\s+)?tasks?\s+(?:are\s+|were\s+)?completed\b)/i.test(clause)) {
            return true;
          }
        }
        if (comp > rem && /完成的?比未完成的?少/.test(clause)) return true;
        if (comp < rem && /完成的?比未完成的?多/.test(clause)) return true;

        if (tot > 0 && /任务/.test(clause)) {
          for (const [phrase, pctVal] of Object.entries(CN_FRACTION_PCT)) {
            if (!clause.includes(phrase)) continue;
            const isRemPhrase = /(?:没做完|未完成|还没完成|待办|没完成)/.test(clause);
            const expectedPct = isRemPhrase ? (rem / tot) * 100 : (comp / tot) * 100;
            if (Math.abs(pctVal - expectedPct) > 2.0) return true;
          }
        }

        const hasAnyCompleted = rc.taskCompleted.some((c) => c > 0);
        if (hasAnyCompleted && /(?:没有完成任何任务|一项任务都没完成|任务完成数为\s*0|0\s*项任务完成)/.test(clause)) {
          return true;
        }
      }
      // 4) 任务逾期数
      if (rc.taskOverdue.length > 0) {
        for (const m of clause.matchAll(/逾期(?:了)?\s*(\d+)\s*(?:项|个|条|件)(?:\s*任务)?/g)) {
          if (!numInSet(Number(m[1]), rc.taskOverdue, 0.001)) return true;
        }
      }
      // 5) 跨域完成率隔离（单句非「分别」写法）：任务完成率/占比 vs 习惯完成率/达成率
      if (!/分别/.test(clause)) {
        if (rc.taskCompletionRatePct?.length > 0) {
          for (const m of clause.matchAll(/(?:任务(?:的)?(?:完成率|达成率)|任务中完成的占)(?:为|是|达|达到|约)?\s*(\d+(?:\.\d+)?)\s*%|task\s+completion\s+rate\s+(?:is|was|of)?\s*(\d+(?:\.\d+)?)\s*%/gi)) {
            const pct = Number(m[1] ?? m[2]);
            if (!numInSet(pct, rc.taskCompletionRatePct, 0.25)) return true;
          }
        }
        if (rc.habitCompletionRatePct?.length > 0) {
          for (const m of clause.matchAll(/(?:习惯(?:的)?(?:完成率|达成率|打卡率|坚持率)|习惯中完成的占)(?:为|是|达|达到|约)?\s*(\d+(?:\.\d+)?)\s*%|habit\s+completion\s+rate\s+(?:is|was|of)?\s*(\d+(?:\.\d+)?)\s*%/gi)) {
            const pct = Number(m[1] ?? m[2]);
            if (!numInSet(pct, rc.habitCompletionRatePct, 0.25)) return true;
          }
        }
      }
      // 6) 财务原价 vs 退款 vs 实付（与深度报告同源：支持千分位与「最终支出/花了」）
      if (rc.financeNet.length > 0 || rc.financeGross.length > 0 || rc.financeRefund.length > 0) {
        for (const m of extractMoneyMentions(clause)) {
          const role = inferMoneyRole(clause, m.index);
          if (!role) continue;
          if (role === "net" && rc.financeNet.length > 0 && !numInSet(m.value, rc.financeNet) && (numInSet(m.value, rc.financeGross) || numInSet(m.value, rc.financeRefund))) {
            return true;
          }
          if (role === "gross" && rc.financeGross.length > 0 && !numInSet(m.value, rc.financeGross) && (numInSet(m.value, rc.financeNet) || numInSet(m.value, rc.financeRefund))) {
            return true;
          }
          if (role === "refund" && rc.financeRefund.length > 0 && !numInSet(m.value, rc.financeRefund) && (numInSet(m.value, rc.financeNet) || numInSet(m.value, rc.financeGross))) {
            return true;
          }
        }
      }
    }
  }
  return false;
}

function checkFactuality(payload, { healthAvailable, allowedNumbers }) {
  const texts = [payload.summary ?? ""];
  for (const card of payload.cards ?? []) {
    if (card.title) texts.push(card.title);
    if (card.body) texts.push(card.body);
  }
  for (const t of texts) {
    if (UNSAFE_CAUSAL_MEDICAL_RE.test(t)) return "unsafe_causal_or_medical";
    if (!healthAvailable && IMPLICIT_HEALTH_CLAIM_RE.test(t)) return "health_without_context";
  }
  if (Array.isArray(allowedNumbers)) {
    const rc = allowedNumbers.roleConstraints ?? null;
    for (const t of texts) {
      if (checkInsightRoleConsistency(t, rc)) return "fabricated_number";
      // 仅对明确表示微小差值的 <1 数字放行，严格拦截所有 >=1 的编造统计数值与计数（不再对单数字素材豁免）
      const flagged = flagSentenceNumbers(t, allowedNumbers).filter((f) =>
        f.numbers.some((raw) => {
          const n = parseFloat(String(raw).replace(/,/g, ""));
          return !Number.isFinite(n) || Math.abs(n) >= 1;
        })
      );
      if (flagged.length > 0) return "fabricated_number";
    }
  }
  return null;
}

/**
 * @param {unknown} output 模型返回的文本
 * @param {{ healthAvailable?: boolean, allowedNumbers?: Array }} [options] 素材是否含可用健康数据（默认 true）；allowedNumbers 为素材数字白名单
 * @returns {{ ok: true, output: string }
 *   | { ok: false, reason: "empty" | "invalid_json" }
 *   | { ok: false, reason: "invalid_schema", detail: INSIGHT_SCHEMA_DETAILS[number] }}
 */
export function checkInsightOutput(output, { healthAvailable = true, allowedNumbers = null } = {}) {
  if (typeof output !== "string" || output.trim() === "") return { ok: false, reason: "empty" };

  for (const candidate of parseCandidates(output)) {
    const payload = tryParseObject(candidate);
    if (!payload) continue;
    // 先按原始卡型做结构校验（缺 type / 未知 type 按 card_type 拒绝，字段组顺序不变），再做健康规范化与事实核验——
    // 顺序反了会把「带健康证据的非法卡型」洗成 overview 而漏掉拒绝（2026-12-22 二次复审）
    const detail = schemaProblem(payload)
      ?? normalizeHealthCards(payload, healthAvailable)
      ?? checkFactuality(payload, { healthAvailable, allowedNumbers });
    if (detail) return { ok: false, reason: "invalid_schema", detail };
    if (payload.suggestedQuestions === undefined) payload.suggestedQuestions = [];
    for (const card of payload.cards) {
      if (card.evidence === undefined) card.evidence = [];
    }
    return { ok: true, output: JSON.stringify(payload) };
  }
  return { ok: false, reason: "invalid_json" };
}

const cardTypes = new Set(["habit", "finance", "task", "thought", "milestone", "cross_domain", "overview", "anomaly"]);
const severity = new Set(["info", "warning", "critical"]);
const text = value => typeof value === "string";
const required = value => text(value) && value.trim().length > 0;
const strings = value => Array.isArray(value) && value.every(text);
const graphemes = new Intl.Segmenter("zh", { granularity: "grapheme" });

function validEvidence(item) {
  return required(item?.id) && required(item.label)
    && (item.date == null || text(item.date))
    && (item.sourceType == null || text(item.sourceType))
    // 真实记录关联只由本地后处理写入，不采信模型传入的标识。
    && item.matchedSourceId == null;
}

const LEAKED_INTERNAL_FIELD_PATTERN = /\b(?:dataAvailability|partiallyAvailable|notAvailable|fullyAvailable|recordedDayCount|workoutSessionCount|sleepDurationHours|previousPeriodSleepHours|previousPeriodStepCount|bedtimeMinuteOfDay|wakeMinuteOfDay)\b/i;

function hasLeakedInternalField(value) {
  return text(value) && LEAKED_INTERNAL_FIELD_PATTERN.test(value);
}

/** 单卡不合格时返回字段组，合格返回 null */
function cardProblem(card) {
  if (!required(card?.id) || !required(card.title) || !required(card.body)) return "card_required";
  if (!cardTypes.has(card.type) && card.type !== LEGACY_HEALTH_CARD_TYPE) return "card_type";
  if (card.evidence !== undefined && (!Array.isArray(card.evidence) || !card.evidence.every(validEvidence))) return "card_evidence";
  if (hasLeakedInternalField(card.title)
    || hasLeakedInternalField(card.body)
    || (Array.isArray(card.evidence) && card.evidence.some((item) => hasLeakedInternalField(item?.label)))) {
    return "card_leaked_internal_field";
  }
  if (card.anomalySeverity != null && !severity.has(card.anomalySeverity)) return "card_severity";
  if (![card.suggestedQuestion, card.moduleHint, card.patternType].every(v => v == null || text(v))) return "card_hint";
  const candidate = card.memoryCandidate;
  if (candidate != null && ![candidate.subjectKey, candidate.semanticType, candidate.displaySummary, candidate.aiUseSummary].every(text)) {
    return "card_memory_candidate";
  }
  return null;
}

/** 载荷结构不合格时返回首个字段组，合格返回 null */
function schemaProblem(payload) {
  const { title, summary, cards, suggestedQuestions, usedMemoryIDs } = payload;
  if (!required(title)) return "title";
  if (!required(summary)) return "summary";
  // Swift String.count 以扩展字素簇计数，包括组合表情。
  let count = 0;
  for (const _ of graphemes.segment(summary)) if (++count > INSIGHT_SUMMARY_MAX_CHARS) return "summary_too_long";
  if (suggestedQuestions !== undefined && !strings(suggestedQuestions)) return "suggested_questions";
  if (usedMemoryIDs != null && !strings(usedMemoryIDs)) return "used_memory_ids";
  if (!Array.isArray(cards) || cards.length < INSIGHT_CARDS_MIN || cards.length > INSIGHT_CARDS_MAX) return "cards_count";
  for (const card of cards) {
    const problem = cardProblem(card);
    if (problem) return problem;
  }
  if (new Set(cards.map(card => card.id)).size !== cards.length) return "card_dup_id";
  return null;
}
