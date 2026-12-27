/**
 * 云端分析执行器（二期 M2a）
 * 快照齐备（queued）的任务在服务端跑完整 Agent 循环：LLM 多轮（need_tools→工具执行→
 * final_claims）→ 结果密文落库 → complete() 即焚（M1 store 已内置）。
 * - 模型调用：每次调用按「本次任务实际使用的路由」解析客户端、模型与参数，请求、日志、
 *   预算同源（2026-12-19 A2 根因修复，见 resolveRoute / callRoute）；输出校验复用
 *   validateAgentLoopContent。
 * - 工具执行：dynamicPlan 走云端查询引擎（快照数据集）；预取静态块直读。
 * - 调度：单实例进程内 fire-and-forget + 启动扫描 queued 孤儿重跑（LLM 重算是
 *   成本问题不是正确性问题，任务级重跑即幂等）。领取走唯一入口（claim），重复唤起不重复执行。
 * - 消息结构为协议最小循环（system+question+toolResults 轮）；iOS 端的记忆/策略
 *   增强上下文在 M2b 对齐。
 */

import { injectServerPrompt, injectPromptTypeMessages } from "../prompts/serverPromptPolicy.js";
import { getPrompt } from "../prompts/promptRegistry.js";
import { generateDeepReport, DeepReportError } from "./deepReport/engine.js";
import { insightMaxTokensFor } from "../config.js";
import { checkInsightOutput, insightRepairInstruction, healthDataAvailable, extractAllowedNumbersFromMaterial } from "./insightOutputValidator.js";
import { backgroundSubject } from "../usage/backgroundCostGuard.js";
import { validateAgentLoopContent } from "../agentResponseValidator.js";
import { GatewayError, describeError } from "../errors.js";
import { describeUpstreamFailure } from "../providers/openAICompatibleProvider.js";
import { createCloudTaskScheduler } from "./cloudTaskScheduler.js";
import { QUOTA_TYPES } from "../usage/quotaPolicy.js";
import { createCloudAnalysisQueryEngine, buildCloudToolCatalog, datasetCoveredFromMs, windowGapMaterial } from "./cloudAnalysisQueryEngine.js";
import { createQuestionTimeResolver } from "./questionTimeResolver.js";
import {
  normalizeGoalScope,
  acceptGoalReview,
  buildGoalScopeBlock,
  seedGoalReviewEvidence,
  sanitizeGoalAdjustmentDraft,
} from "./goalScopeContract.js";

const MAX_LLM_ROUNDS = 12;
/** 单个逻辑模型调用（一轮）的总传输尝试上限：首次 + 至多 2 次重发 */
const MAX_PROVIDER_RETRIES = 3;
// period_replay 输出校验：首次 + 重试 1 次（成本上限 2×，且只发生在无效输出时）
const REPLAY_OUTPUT_MAX_ATTEMPTS = 2;
/**
 * 单轮任务（回放/摘要/规划）跨「传输重试 + 输出修复」共用的真实请求上限。
 * 两个上限各自成立时最坏可达 3×2=6 次真实请求；共用一个预算把最坏情况压到 3 次。
 */
const MAX_SINGLE_SHOT_ATTEMPTS = 3;
/** 退避：1 秒起步、每次翻倍、封顶 8 秒（只在上一次失败之后等，最后一次失败后不等） */
const RETRY_BACKOFF_BASE_MS = 1_000;
const RETRY_BACKOFF_CAP_MS = 8_000;
/** 限流：服务端要求等待超过此时长就不等了（任务失败好过占着并发名额长时间干等） */
const MAX_RATE_LIMIT_WAIT_MS = 30_000;
/** 请求超时属于「已发出、结果不明」：最多补发 1 次，避免重复计费被重试放大 */
const MAX_TIMEOUT_RETRIES = 1;
/**
 * 周期回放的任务级总时间预算（2026-12-21 执行包 B2）：从本次执行起算，覆盖所有模型调用、
 * 退避与校验；到点即以明确失败收尾并释放额度。线上两次失败都是「首次 52 秒返回后原样重发、
 * 再两次 60 秒超时」共 173 秒。90 秒是待线上数据验证的实验起点，不是既有 SLA。
 */
const REPLAY_TOTAL_BUDGET_MS = 90_000;
/** 修复轮附加的消息开头：只说明上一轮未通过，不回填模型原文 */
const REPAIR_PREAMBLE = "上一次输出未通过格式校验，未保存。请基于同样的素材重新输出完整 JSON，不要解释。要求：";
/** 给终态写入、额度提交/释放与推送留出的收尾时间 */
const DEADLINE_RESERVE_MS = 8_000;
/** 剩余不足这个数就不值得再发一次请求（发出去也多半读不完） */
const DEADLINE_MIN_CALL_MS = 15_000;
/**
 * 供应商请求上的 purpose：预算归属键而非业务用途——不在后台成本守卫的集合内，
 * 后台预算由执行器按每次真实尝试显式预留，避免与包装层双重计入。
 * 业务用途另由 logPurpose 表达（cloud_*）。
 */
const PROVIDER_REQUEST_PURPOSE = "agent_loop";

/** 执行器自己抛出的受控失败：code 是受控枚举，message 是可以直接给用户看的文案 */
class CloudTaskError extends Error {
  constructor(code, userText) {
    super(userText);
    this.name = "CloudTaskError";
    this.code = code;
  }
}

/** 任务在执行中失去继续资格（被取消 / 被改状态 / 过期 / 被关停中止），调用链据此统一停下 */
class TaskStopped extends Error {
  constructor(state) {
    super(`TASK_STOPPED_${String(state).toUpperCase()}`);
    this.name = "TaskStopped";
    this.state = state; // cancelled | not_running | expired | aborted | deadline
  }
}

/** 单轮任务的真实请求预算：传输重试与输出修复共用，用尽即停 */
function createAttemptBudget(total) {
  let used = 0;
  return {
    take() {
      if (used >= total) return false;
      used += 1;
      return true;
    },
    hasRoom() {
      return used < total;
    },
    get used() {
      return used;
    },
  };
}

/** 把一次等待与中止信号赛跑：信号触发即刻结束，不依赖供应商客户端是否响应中止 */
function raceAbort(promise, signal) {
  if (!signal) return promise;
  return new Promise((resolve, reject) => {
    const onAbort = () => reject(new TaskStopped("aborted"));
    if (signal.aborted) {
      onAbort();
      // 原请求已随 clientSignal 中止；迟到的结果/异常不得变成未处理 rejection
      promise.then(() => {}, () => {});
      return;
    }
    const settle = (fn) => (value) => { signal.removeEventListener("abort", onAbort); fn(value); };
    signal.addEventListener("abort", onAbort, { once: true });
    promise.then(settle(resolve), settle(reject));
  });
}

/**
 * 各任务类型的额度身份：消耗哪个池、动作号前缀。
 * 台账的幂等键 = 动作号 + 主体 + 池 + 周期，同一任务跨重启、跨重试都落在同一笔上。
 */
function quotaIdentityFor(taskType, taskId) {
  if (taskType === "period_replay") return { quotaType: "memoryInsight", actionId: `cloud-period-replay-${taskId}` };
  if (taskType === "context_plan") return { quotaType: "chat", actionId: `cloud-context-plan-${taskId}` };
  if (taskType === "deep_report") return { quotaType: "deepAnalysis", actionId: `cloud-deep-report-${taskId}` };
  return { quotaType: "deepAnalysis", actionId: `cloud-deep-analysis-${taskId}` };
}

function backoffMsFor(attempt) {
  return Math.min(RETRY_BACKOFF_BASE_MS * 2 ** (attempt - 1), RETRY_BACKOFF_CAP_MS);
}

/** 默认时钟：真实等待，可被中止信号打断（关停时不必等完整段退避） */
function defaultClock() {
  return {
    now: () => Date.now(),
    sleep: (ms, signal) => new Promise((resolve, reject) => {
      if (signal?.aborted) {
        reject(new TaskStopped("aborted"));
        return;
      }
      const timer = setTimeout(resolve, ms);
      signal?.addEventListener("abort", () => {
        clearTimeout(timer);
        reject(new TaskStopped("aborted"));
      }, { once: true });
    }),
  };
}

/** 与查询引擎同构的 sanitize（metricKey/rows 证据 ID 的规范段）。 */
function sanitizeToken(value) {
  return String(value ?? "").toLowerCase().replace(/[^a-z0-9]/g, "_");
}

/**
 * 冻结回答任务（AnalysisAnswerTaskV1 的服务端归一化，2026-09-19 方案任务2）。
 * 客户端在快照 JSON 顶层附带 answerTask（scenarioID/问题类型/主时间范围等）；
 * 旧客户端不附带时按保守默认任务运行，不破坏旧协议。字段缺省用 unknown/空，
 * 不让模型补猜——任务范围由代码冻结，模型只负责在范围内工作。
 */
// S03（2026-10-04 体检）：快照覆盖完整性提取——iOS 快照每个数据集携带
// totalRows（截断前总量）与 coveredFrom（快照内最老一行）；此处原样回显进
// 结果，客户端据此在报告范围行标注截断。旧快照无元数据时 total=provided。
/** 问句窗口 vs 数据覆盖的对账（2026-11-09 口径通用化，全数据集生效）：
 * 任一数据集实际覆盖起点实质晚于冻结问句窗口起点时，开局就把这一事实
 * 告知模型、并如实记进结果载荷——结论口径的确定性依据由代码算出，
 * 不依赖模型自己发现「查出来的数没有问句说的那么长」。 */
function windowCoverageShortfalls(snapshot, answerTask) {
  const range = answerTask?.primaryTimeRange;
  if (!range) return [];
  const out = [];
  for (const [name, dataset] of Object.entries(snapshot?.datasets ?? {})) {
    const coveredFromMs = datasetCoveredFromMs(dataset);
    if (coveredFromMs == null) continue;
    const gapMs = coveredFromMs - range.startMs;
    if (!windowGapMaterial(gapMs, range.startMs, range.endMs)) continue;
    out.push({ dataset: name, coveredFromMs, shortfallDays: Math.round(gapMs / 86_400_000) });
  }
  return out;
}

/** 从 ISO8601 字符串解析时区偏移（分钟），如 "+08:00" → 480，"-05:00" → -300，"Z" → 0；解析失败返回 null。 */
export function parseIsoTimezoneOffsetMinutes(isoText) {
  if (typeof isoText !== "string") return null;
  const trimmed = isoText.trim();
  if (!trimmed) return null;
  if (trimmed.endsWith("Z") || trimmed.endsWith("z")) return 0;
  const match = trimmed.match(/([+-])(\d{2}):?(\d{2})$/);
  if (!match) return null;
  const sign = match[1] === "-" ? -1 : 1;
  const hours = Number(match[2]);
  const minutes = Number(match[3]);
  if (!Number.isFinite(hours) || !Number.isFinite(minutes)) return null;
  return sign * (hours * 60 + minutes);
}

/** 从快照样本（coveredFrom / rows[].occurredAt / generatedAt）提取用户本地时区偏移，避免 UTC 日期错位 1 天。 */
export function extractSnapshotTimezoneOffsetMinutes(snapshot) {
  const datasets = snapshot?.datasets;
  if (datasets && typeof datasets === "object") {
    for (const dataset of Object.values(datasets)) {
      const fromCovered = parseIsoTimezoneOffsetMinutes(dataset?.coveredFrom);
      if (fromCovered != null && fromCovered !== 0) return fromCovered;
      if (Array.isArray(dataset?.rows)) {
        for (const row of dataset.rows.slice(0, 3)) {
          const fromRow = parseIsoTimezoneOffsetMinutes(row?.occurredAt);
          if (fromRow != null && fromRow !== 0) return fromRow;
        }
      }
    }
  }
  const fromGenerated = parseIsoTimezoneOffsetMinutes(snapshot?.generatedAt);
  return fromGenerated ?? 0;
}

/** 按指定时区偏移（分钟）将毫秒时间戳格式化为 YYYY-MM-DD。 */
export function formatLocalDay(ms, offsetMinutes = 0) {
  const shifted = new Date(ms + offsetMinutes * 60_000);
  return shifted.toISOString().slice(0, 10);
}

/** 按指定时区偏移（分钟）将毫秒时间戳格式化为 YYYY-MM-DD HH:MM。 */
export function formatLocalDateTime(ms, offsetMinutes = 0) {
  const shifted = new Date(ms + offsetMinutes * 60_000);
  return shifted.toISOString().slice(0, 16).replace("T", " ");
}

function windowCoverageNotice(shortfalls, range, offsetMinutes = 0) {
  if (shortfalls.length === 0 || !range) return "";
  const fmtDay = (ms) => formatLocalDay(ms, offsetMinutes);
  const list = shortfalls
    .map((s) => `${s.dataset}（自 ${fmtDay(s.coveredFromMs)} 起，缺口约 ${s.shortfallDays} 天）`)
    .join("、");
  return `\n<window_coverage_notice>\n问句时间范围「${range.label}」自 ${fmtDay(range.startMs)} 起，但以下数据实际覆盖晚于它：${list}。\n结论必须如实按数据实际覆盖口径表述（如「自 ${fmtDay(shortfalls[0].coveredFromMs)} 以来的…」并注明数据起点），不得沿用问句的更大时间窗；缺口区间内没有任何记录，不得推断。\n</window_coverage_notice>\n`;
}

function snapshotCoverage(snapshot, answerTask = null) {
  const datasets = snapshot?.datasets;
  if (!datasets || typeof datasets !== "object") return null;
  const offsetMinutes = extractSnapshotTimezoneOffsetMinutes(snapshot);
  const shortfalls = windowCoverageShortfalls(snapshot, answerTask);
  const shortfallByDataset = new Map(shortfalls.map((s) => [s.dataset, s]));
  const coverage = {};
  for (const [name, dataset] of Object.entries(datasets)) {
    const provided = Array.isArray(dataset?.rows) ? dataset.rows.length : 0;
    const total = Number.isInteger(dataset?.totalRows) ? dataset.totalRows : provided;
    const shortfall = shortfallByDataset.get(name) ?? null;
    coverage[name] = {
      totalRows: total,
      providedRows: provided,
      truncated: provided < total,
      coveredFrom: typeof dataset?.coveredFrom === "string" ? dataset.coveredFrom : null,
      // 口径缺口（2026-11-09 通用化）：问句窗口起点 vs 数据实际覆盖起点（按快照本地时区格式化）
      questionStart: answerTask?.primaryTimeRange
        ? formatLocalDay(answerTask.primaryTimeRange.startMs, offsetMinutes)
        : null,
      windowShortfallDays: shortfall ? shortfall.shortfallDays : null,
    };
  }
  return coverage;
}

function normalizeAnswerTask(snapshot, fallbackQuestion) {
  const raw = snapshot?.answerTask;
  const cutoffISO = snapshot?.generatedAt ?? null;  const questionKindWhitelist = new Set(["fact", "comparison", "diagnosis", "correlation", "decision", "general"]);
  const task = {
    scenarioID: typeof raw?.scenarioID === "string" && raw.scenarioID ? raw.scenarioID : null,
    userQuestion: typeof raw?.userQuestion === "string" && raw.userQuestion.trim()
      ? raw.userQuestion.trim()
      : fallbackQuestion,
    questionKind: questionKindWhitelist.has(raw?.questionKind) ? raw.questionKind : "general",
    primaryTimeRange: null,
    snapshotCutoffAt: cutoffISO,
    requestedDomains: Array.isArray(raw?.requestedDomains)
      ? raw.requestedDomains.filter((d) => typeof d === "string")
      : [],
    answerChecklist: Array.isArray(raw?.answerChecklist)
      ? raw.answerChecklist.filter((item) => typeof item === "string" && item.trim())
      : [],
  };
  const range = raw?.primaryTimeRange;
  const toMs = (value) => {
    const n = Number(value);
    if (!Number.isFinite(n)) return null;
    if (n >= 1e11) return n;
    if (n >= 1e8) return n * 1000;
    return null;
  };
  const startMs = toMs(range?.start);
  const endMs = toMs(range?.end);
  if (startMs != null && endMs != null && startMs < endMs) {
    task.primaryTimeRange = {
      label: typeof range.label === "string" ? range.label : "分析范围",
      startMs,
      endMs,
    };
  }
  return task;
}

/** 冻结任务段文案（拼进 system prompt）：用户可见问题原样保留，范围/类型/清单
 * 由代码声明，模型不得改写。旧客户端无 answerTask 时退化为最小任务（仅问题+
 * 快照截止），行为与旧版一致。taskType（deep_analysis 等）由代码声明，
 * 供 v23 契约的「深度分析展开豁免」做确定性识别，不靠模型从问句猜。 */
function buildFrozenTaskBlock(task, availableSources, taskType, offsetMinutes = 0) {
  const fmt = (ms) => formatLocalDateTime(ms, offsetMinutes);
  const lines = [
    "【本轮冻结任务（系统生成，范围不得改写）】",
    `用户问题（原话）：${task.userQuestion}`,
    `问题类型：${task.questionKind}`,
  ];
  if (taskType) lines.push(`任务类型：${taskType}`);
  if (task.scenarioID) lines.push(`场景：${task.scenarioID}`);
  if (task.primaryTimeRange) {
    lines.push(`主时间范围：${fmt(task.primaryTimeRange.startMs)} 至 ${fmt(task.primaryTimeRange.endMs)}（${task.primaryTimeRange.label}；Unix 秒 ${Math.floor(task.primaryTimeRange.startMs / 1000)}-${Math.floor(task.primaryTimeRange.endMs / 1000)}；dynamicPlan.timeRange 优先引用此范围）`);
  } else {
    // 无冻结窗兜底（2026-09-24「最近两个月答成180天」复盘）：词表外的口语时间
    // 表达客户端解析不到时窗口缺失，模型行为不稳定——同一问句有的轮次自行
    // 领悟、有的全窗查询。给确定性指令：问句含时间表述必须按它换算窗口。
    lines.push("主时间范围：未冻结。若用户问题原话包含时间范围表述（如最近N天/周/月/年、某月起），必须按该表述换算 timeRange 查询，不得默认全窗口；回答开头注明实际分析的时间范围。");
  }
  if (task.snapshotCutoffAt) lines.push(`快照截止：${task.snapshotCutoffAt}（历史查询不得越过）`);
  if (task.availableSourcesHint) lines.push(`可用数据源：${task.availableSourcesHint}`);
  else if (availableSources.length > 0) lines.push(`可用数据源：${availableSources.join("、")}`);
  if (task.answerChecklist.length > 0) {
    lines.push(`回答清单（逐项回答，缺证据的项明确说不能判断）：${task.answerChecklist.map((item, i) => `(${i + 1})${item}`).join("；")}`);
  }
  return lines.join("\n");
}

/** 数值一致性核验用的数字提取：忽略个位数与年份（1900-2099），其余须能在
 * 已核验数字集合中找到（±2% 或 ×100/÷100 的百分比换算），否则视为叙事编数。
 * 带百分号的个位数例外（2026-11-09 恩格尔复现实锤）：「5.3%」是比例断言，
 * 不是序数/月份噪声——跳过它等于给 10% 以下的比例数字开了免检通道。 */
function extractCheckableNumbers(text) {
  const matches = String(text ?? "").match(/\d+(?:\.\d+)?%?/g) ?? [];
  const numbers = [];
  for (const match of matches) {
    const value = Number(match.replace(/%$/, ""));
    if (!Number.isFinite(value)) continue;
    if (value < 10 && !match.endsWith("%")) continue;
    const asInt = Math.round(value);
    if (Number.isInteger(value) && asInt >= 1900 && asInt <= 2099 && match.length === 4) continue;
    numbers.push(value);
  }
  return numbers;
}

function numberMatchesAllowed(value, allowed) {
  for (const allowedValue of allowed) {
    if (Math.abs(Math.abs(value) - Math.abs(allowedValue)) <= Math.max(0.05, Math.abs(allowedValue) * 0.02)) return true;
    if (Math.abs(value * 100 - allowedValue) <= Math.max(0.05, Math.abs(allowedValue) * 0.02)) return true;
    if (Math.abs(value - allowedValue * 100) <= Math.max(0.05, Math.abs(allowedValue) * 0.02)) return true;
  }
  return false;
}

/** 派生数字放行（2026-11-09 恩格尔系数事故根治）：比例/系数/差值类答案的
 * 数字本身不在任何台账里（台账只有底数），原规则必然整条撤回→诚实失败。
 * 放行边界与引擎 sanctioned 派生算子（difference/ratio/percentageChange）同族：
 * 数字必须能由**本条 claim 已核数字**（保留断言值/所引证据原文数字/正文里
 * 单独过了白名单的数字）两两经 差/和/商/商×100/环比 算出。防编数闸门不放松：
 * ①底数池是 claim 局部的小集合，不是全台账两两组合；②空台账（S02 编 99999
 * 穿透事故）无已核底数，派生路径同样不可达；③编造数字要借道，必须同时给出
 * 能精确算出它的两个真实底数——那已不是编数，读者可直接复算。 */
function derivedNumberAllowed(value, verifiedOperands) {
  const close = (candidate) => candidate != null
    && Math.abs(value - candidate) <= Math.max(0.05, Math.abs(candidate) * 0.02);
  for (let i = 0; i < verifiedOperands.length; i += 1) {
    for (let j = 0; j < verifiedOperands.length; j += 1) {
      if (i === j) continue;
      const a = verifiedOperands[i];
      const b = verifiedOperands[j];
      if (close(a - b) || close(a + b)) return true;
      if (b === 0) continue;
      if (close(a / b) || close((a / b) * 100)) return true;
      if (close(((a - b) / b) * 100)) return true;
    }
  }
  return false;
}

// 空台账定性拦截（2026-10-04 体检 AI02-C / R01）词表：整场没有任何指标入账时，
// 含定性规律表述且不带诚实降级说明的 claim 不可能有数据支持。只收窄用于
// ledgerHasMetrics === false 的实锤场景；有台账时的逐条定性-证据绑定属
// factRole 语义分层（AI02 第二步），不用词表粗规则扩大拦截面。
const QUALITATIVE_PATTERN_TOKENS = [
  "主要", "为主", "最多", "最少", "持续上升", "持续下降", "不断上升", "不断下降",
  "越来越多", "越来越少", "大幅", "显著", "集中在", "大部分", "多为", "偏多", "偏少",
  "高频", "习惯性", "总是", "每次都",
];
const HONEST_LIMITATION_TOKENS = [
  "无法判断", "不能判断", "无法确定", "说不准", "记录不足", "数据不足", "没有足够",
  "暂无数据", "尚未记录", "未记录", "看不出", "缺少",
];

function containsAnyToken(text, tokens) {
  return tokens.some((token) => text.includes(token));
}

// —— 全景体检（2026-11-01 复查意见必修 2/3）：代码闸门，不靠提示词自觉 ——

// 必修 3：动机/情绪类解读词表。interpretation 含这些词且该 claim 未引用
// 想法/记忆类证据时，解读没有任何主观记录支撑 → 剥离该字段并记 warning
//（claim 本身保留）。「高压环境下的补偿性消费」那次事故的直接防线。
const MOTIVE_INTERPRETATION_TOKENS = [
  "高压", "压力", "解压", "补偿", "宣泄", "放纵", "焦虑", "空虚", "孤独",
  "逃避", "报复性", "犒劳", "奖励自己", "情绪化", "自我安慰", "排解",
];

// 必修 2：全景领域映射——快照数据集 → 报告必须覆盖的六域。
// memory/insight/profile/conversation/anniversary 不计入覆盖义务。
function panoramaDomainOfDataset(datasetName) {
  if (typeof datasetName !== "string") return null;
  if (datasetName.startsWith("finance.")) return "finance";
  if (datasetName.startsWith("health.")) return "health";
  if (datasetName.startsWith("habit.")) return "habit";
  if (datasetName.startsWith("task.")) return "task";
  if (datasetName.startsWith("thought.")) return "thought";
  if (datasetName.startsWith("goal.")) return "goal";
  return null;
}

// 活跃领域：冻结主时间窗内有行的领域（结构化推导，不解析台账文本）；
// 无冻结窗时退化为「数据集在场即活跃」。
function activePanoramaDomains(snapshot, answerTask) {
  const win = answerTask?.primaryTimeRange ?? null;
  const domains = new Set();
  for (const [name, dataset] of Object.entries(snapshot?.datasets ?? {})) {
    const domain = panoramaDomainOfDataset(name);
    if (!domain) continue;
    if (!win) { domains.add(domain); continue; }
    const hasRow = (dataset?.rows ?? []).some((row) => {
      const t = Date.parse(row?.occurredAt ?? "");
      return Number.isFinite(t) && t >= win.startMs && t <= win.endMs;
    });
    if (hasRow) domains.add(domain);
  }
  return domains;
}

// 已覆盖领域：claim 显式 domain 字段（合法值）+ 断言/引用证据所属数据集推导。
function coveredPanoramaDomains(claims, metricEvidence, evidenceDatasets) {
  const domains = new Set();
  const metricByKey = new Map();
  for (const metric of metricEvidence.values()) {
    if (!metricByKey.has(metric.metricKey)) metricByKey.set(metric.metricKey, []);
    metricByKey.get(metric.metricKey).push(metric);
  }
  for (const claim of claims) {
    if (typeof claim.domain === "string" && ["finance", "health", "habit", "task", "thought", "goal"].includes(claim.domain)) {
      domains.add(claim.domain);
    }
    for (const assertion of claim.metricAssertions ?? []) {
      for (const metric of metricByKey.get(assertion.metricKey) ?? []) {
        const domain = panoramaDomainOfDataset(metric.dataset);
        if (domain) domains.add(domain);
      }
    }
    for (const id of claim.evidenceIDs ?? []) {
      const domain = panoramaDomainOfDataset(evidenceDatasets.get(id) ?? "");
      if (domain) domains.add(domain);
    }
  }
  return domains;
}

/**
 * 交付核验（2026-09-19 方案任务1 §3.4）：final_claims 落库/提交额度/推送「完成」
 * 之前的云端专用闸门。「JSON 合法」不等于「可交付」：
 * - 空 claims 不允许完成（可解释缺口必须以 claim 形式说出，或走诚实失败）；
 * - 每条数字断言必须与本次工具 Ledger 一致（metricKey 存在 + 数值对上），
 *   对不上的断言降级剥离并记 warning；
 * - 引用不存在的 evidence ID 直接剥离；
 * - 正文数字核验（2026-10-04 体检 AI02-A，堵 R02/R03）：displayText/summary 里的
 *   可核对数字必须被 Ledger 已核验值、本条保留断言或所引证据原文支持——此前
 *   正文从不数字对账，挂一条合法引用即可让编造金额（真实 74 写 9999）照常交付。
 *   对不上 → 整条撤回进修复轮，不再「剥断言留正文」；
 * - 空台账定性拦截（AI02-C，堵 R01）：整场无指标入账时，定性规律表述
 *   （"主要/最多/持续上升"）且无诚实降级说明的 claim 撤回，不再仅记
 *   NO_TOOL_EVIDENCE 后照常 completed；
 * - claimTitle/title/narrativeSummary/keyInsight 出现 Ledger 与 claims 都不支持的
 *   数字时清空该字段（iOS 端有 claims 拼接回退，不丢事实）。
 * 撤回的 claim 记入 droppedClaims（带原因摘要）：主循环据此触发修复轮，
 * 修复轮后仍被撤回的 claim 不交付。
 * 返回 { claims, droppedClaims, warnings, title, narrativeSummary, keyInsight, emptyClaims }。
 */
function verifyDelivery(output, { metricLedger, validEvidenceIDs, evidenceTexts, financeLedgerNumbers = [], evidenceDatasets = new Map() }) {
  // S2 融合版（2026-10-18）：iOS 快照注入的确定性台账数字是合法白名单来源——
  // 模型直接引用台账数字时，工具 Ledger 可能没有同值指标，不并白名单会误撤正确结论。
  const SELF_TALK_TOKENS = ["等等", "让我重新", "此处需修正", "重新核对", "不对，", "抱歉，我", "嗯，", "算了，"];
  const containsSelfTalk = (text) => SELF_TALK_TOKENS.some((t) => text.includes(t));
  const warnings = [];
  const dropped = [];
  const ledgerHasMetrics = metricLedger.size > 0;
  // 同 metricKey 可能对应多个分组（中文分组 sanitize 撞名），断言与任一分组值对上即通过
  const ledgerByMetricKey = new Map();
  for (const entry of metricLedger.values()) {
    if (!ledgerByMetricKey.has(entry.metricKey)) ledgerByMetricKey.set(entry.metricKey, []);
    ledgerByMetricKey.get(entry.metricKey).push(entry);
  }
  const claims = [];
  // claimTitle（v23 点破式标题）数字核验的白名单底座：Ledger 已核验值 +
  // 本条 claim 正文/断言的数字。claimTitle 自身不进白名单（自证无核验意义）。
  const ledgerNumbers = [...financeLedgerNumbers];
  for (const metric of metricLedger.values()) {
    ledgerNumbers.push(metric.value);
    if (metric.baselineValue != null) ledgerNumbers.push(metric.baselineValue);
  }
  for (const claim of output.claims ?? []) {
    const sanitized = { ...claim };
    // 输出污染（S2）：自我对话/修正过程混进交付文本=整条撤回（实验实锤 flash 级
    // 模型会把「等等，让我重新核对」写进 displayText）
    const claimFullText = `${sanitized.displayText ?? ""}${sanitized.summary ?? ""}${sanitized.claimTitle ?? ""}`;
    if (containsSelfTalk(claimFullText)) {
      warnings.push(`SELF_TALK_CLAIM:${sanitized.id ?? "claim"}`);
      dropped.push({ id: sanitized.id ?? null, reason: "输出混入自我核对/修正过程", excerpt: claimFullText.slice(0, 60) });
      continue;
    }
    // 数字断言逐条对账
    const keptAssertions = [];
    for (const assertion of sanitized.metricAssertions ?? []) {
      const candidates = ledgerByMetricKey.get(assertion.metricKey) ?? [];
      if (candidates.length === 0) {
        warnings.push(`METRIC_UNKNOWN:${assertion.metricKey}`);
        continue;
      }
      const valueOk = assertion.value == null
        || candidates.some((c) => Math.abs(assertion.value - c.value) <= Math.max(0.05, Math.abs(c.value) * 0.02));
      const baselineOk = assertion.baselineValue == null
        || candidates.some((c) => c.baselineValue == null
          || Math.abs(assertion.baselineValue - c.baselineValue) <= Math.max(0.05, Math.abs(c.baselineValue) * 0.02));
      if (!valueOk || !baselineOk) {
        warnings.push(`METRIC_MISMATCH:${assertion.metricKey}`);
        continue;
      }
      keptAssertions.push(assertion);
    }
    sanitized.metricAssertions = keptAssertions;
    // 引用剥离：不在本轮证据池的 ID 一律剔除
    if (Array.isArray(sanitized.evidenceIDs) && sanitized.evidenceIDs.length > 0) {
      const keptIDs = sanitized.evidenceIDs.filter((id) => validEvidenceIDs.has(id));
      if (keptIDs.length !== sanitized.evidenceIDs.length) {
        warnings.push(`EVIDENCE_DROPPED:${sanitized.id ?? "claim"}`);
      }
      sanitized.evidenceIDs = keptIDs;
    }
    const hasAssertion = (sanitized.metricAssertions ?? []).length > 0;
    const hasEvidence = (sanitized.evidenceIDs ?? []).length > 0;
    const text = `${sanitized.displayText ?? ""}${sanitized.summary ?? ""}`;
    // 含数字的 claim 既无断言也无引用 = 未经核验的数字，一律剥离（定性 claim 保留）。
    // 2026-10-04 体检 S02：此前「整场没查到指标」的会话按降级保留数字结论——
    // 合成复现实锤空数据 + 编造「本月支出 99999 元」可穿透防线交付 completed。
    // 现在无论台账是否有数，数字结论必须挂得上断言/引用，挂不上就剥离；
    // 全部剥空走既有诚实失败路径（修复轮 → 仍空 → failed）。
    const claimNums = extractCheckableNumbers(text);
    const ledgerSupported = claimNums.length > 0
      && financeLedgerNumbers.length > 0
      && claimNums.every((n) => numberMatchesAllowed(n, financeLedgerNumbers));
    if (!hasAssertion && !hasEvidence && claimNums.length > 0 && !ledgerSupported) {
      warnings.push(`NUMERIC_CLAIM_UNVERIFIED:${sanitized.id ?? "claim"}`);
      dropped.push({ id: sanitized.id ?? null, reason: "数字既无断言也无引用支撑", excerpt: text.slice(0, 60) });
      continue;
    }
    // 正文数字核验（AI02-A）：白名单 = Ledger 已核验值 + 本条保留断言 +
    // 本条所引证据的原文摘要数字。行证据的单笔金额（excerpt 里出现）与
    // 聚合值都能过；凭空编造或心算差值（未查派生指标）对不上 → 整条撤回。
    // 数值与口径交给确定性计算，模型负责解释——与报告 AI02 产品决策一致。
    const claimNumbersAllowed = [...ledgerNumbers];
    // 派生放行底数池（claim 局部）：保留断言值 + 所引证据原文数字 +
    // 正文里单独过了白名单的数字。见 derivedNumberAllowed 注释。
    const claimOperands = new Set();
    for (const assertion of sanitized.metricAssertions ?? []) {
      if (assertion.value != null) {
        claimNumbersAllowed.push(assertion.value);
        claimOperands.add(assertion.value);
      }
      if (assertion.baselineValue != null) {
        claimNumbersAllowed.push(assertion.baselineValue);
        claimOperands.add(assertion.baselineValue);
      }
    }
    for (const id of sanitized.evidenceIDs ?? []) {
      const excerpt = evidenceTexts.get(id);
      if (!excerpt) continue;
      const excerptNumbers = extractCheckableNumbers(excerpt);
      claimNumbersAllowed.push(...excerptNumbers);
      for (const n of excerptNumbers) claimOperands.add(n);
    }
    for (const n of extractCheckableNumbers(text)) {
      if (numberMatchesAllowed(n, claimNumbersAllowed)) claimOperands.add(n);
    }
    const badBodyNumbers = extractCheckableNumbers(text)
      .filter((n) => !numberMatchesAllowed(n, claimNumbersAllowed)
        && !derivedNumberAllowed(n, [...claimOperands]));
    if (badBodyNumbers.length > 0) {
      warnings.push(`CLAIM_NUMBERS_UNVERIFIED:${sanitized.id ?? "claim"}:${badBodyNumbers.join("/")}`);
      dropped.push({ id: sanitized.id ?? null, reason: `数字与工具结果不一致（${badBodyNumbers.join("/")}）`, excerpt: text.slice(0, 60) });
      continue;
    }
    // 空台账定性拦截（AI02-C）：无任何指标入账时定性规律不可能有数据支持；
    // 诚实降级（"记录不足/无法判断"）与一般性建议不受影响。
    if (!ledgerHasMetrics
      && containsAnyToken(text, QUALITATIVE_PATTERN_TOKENS)
      && !containsAnyToken(text, HONEST_LIMITATION_TOKENS)) {
      warnings.push(`QUALITATIVE_CLAIM_NO_EVIDENCE:${sanitized.id ?? "claim"}`);
      dropped.push({ id: sanitized.id ?? null, reason: "无数据支持却输出定性规律", excerpt: text.slice(0, 60) });
      continue;
    }
    // claimTitle 数字一致性：标题里出现的数字必须被本条正文/断言或 Ledger 支持，
    // 对不上清空该标题（编数标题宁缺毋滥，iOS 端有短句回退不丢卡）。
    if (typeof sanitized.claimTitle === "string" && sanitized.claimTitle.trim()) {
      const claimAllowed = [...ledgerNumbers, ...extractCheckableNumbers(sanitized.displayText), ...extractCheckableNumbers(sanitized.summary)];
      for (const assertion of sanitized.metricAssertions ?? []) {
        if (assertion.value != null) claimAllowed.push(assertion.value);
        if (assertion.baselineValue != null) claimAllowed.push(assertion.baselineValue);
      }
      const badTitleNumbers = extractCheckableNumbers(sanitized.claimTitle).filter((n) => !numberMatchesAllowed(n, claimAllowed));
      if (badTitleNumbers.length > 0) {
        warnings.push(`CLAIM_TITLE_INCONSISTENT:${sanitized.id ?? "claim"}`);
        sanitized.claimTitle = null;
      }
    }
    // 必修 3：无依据的动机/情绪解读闸门——interpretation 含动机词且该 claim
    // 未引用想法/记忆类证据（唯一合法的主观记录来源）时剥离字段并记 warning。
    if (typeof sanitized.interpretation === "string" && sanitized.interpretation.trim()) {
      const grounded = (sanitized.evidenceIDs ?? []).some((id) => {
        const dataset = evidenceDatasets.get(id) ?? "";
        return dataset.startsWith("thought") || dataset.startsWith("memory");
      });
      if (!grounded && containsAnyToken(sanitized.interpretation, MOTIVE_INTERPRETATION_TOKENS)) {
        warnings.push(`INTERPRETATION_UNGROUNDED:${sanitized.id ?? "claim"}`);
        sanitized.interpretation = null;
      }
    }
    claims.push(sanitized);
  }
  if (ledgerHasMetrics === false && claims.length > 0) {
    warnings.push("NO_TOOL_EVIDENCE");
  }

  // v27 报告结构核验：引用必须落在幸存 claims；kicker/caption/sub/notes 的数字
  // 必须有白名单支持（坏数字→置空该字段；段落引用全灭→丢段；全灭→整体降级 null）
  const survivingIDs = new Set(claims.map((c) => c.id).filter(Boolean));
  let verifiedReport = null;
  if (output.reportStructure && typeof output.reportStructure === "object") {
    const rs = output.reportStructure;
    const narrativeAllowed = () => {
      const pool = [];
      for (const metric of metricLedger.values()) {
        pool.push(metric.value);
        if (metric.baselineValue != null) pool.push(metric.baselineValue);
      }
      for (const claim of claims) {
        pool.push(...extractCheckableNumbers(claim.displayText), ...extractCheckableNumbers(claim.summary));
        for (const a of claim.metricAssertions ?? []) {
          if (a.value != null) pool.push(a.value);
          if (a.baselineValue != null) pool.push(a.baselineValue);
        }
      }
      pool.push(...financeLedgerNumbers);
      return pool;
    };
    const rsPool = narrativeAllowed();
    const badNarrative = (text) => typeof text === "string"
      && extractCheckableNumbers(text).some((n) => !numberMatchesAllowed(n, rsPool));
    const sections = [];
    for (const sec of Array.isArray(rs.sections) ? rs.sections : []) {
      if (!sec || typeof sec !== "object") continue;
      const paragraphIDs = (Array.isArray(sec.paragraphClaimIDs) ? sec.paragraphClaimIDs : [])
        .filter((id) => survivingIDs.has(id));
      if (paragraphIDs.length === 0) continue; // 段落证据全灭：整节丢弃
      let chartHint = null;
      if (sec.chartHint && typeof sec.chartHint === "object"
        && ["trend", "delta"].includes(sec.chartHint.kind)
        && typeof sec.chartHint.dataset === "string" && sec.chartHint.dataset
        && !badNarrative(sec.chartHint.caption)) {
        chartHint = { kind: sec.chartHint.kind, dataset: sec.chartHint.dataset, caption: sec.chartHint.caption ?? "" };
      } else if (sec.chartHint) {
        warnings.push("CHART_HINT_DROPPED");
      }
      let notice = null;
      if (sec.notice && typeof sec.notice === "object" && survivingIDs.has(sec.notice.bodyClaimID)
        && !badNarrative(sec.notice.window)) {
        notice = { bodyClaimID: sec.notice.bodyClaimID, window: sec.notice.window ?? "" };
      }
      const kicker = typeof sec.kicker === "string" && !badNarrative(sec.kicker) ? sec.kicker : null;
      sections.push({ no: sec.no ?? "", title: sec.title ?? "", kicker, paragraphClaimIDs: paragraphIDs, chartHint, notice });
    }
    const conclusionItems = (Array.isArray(rs.conclusionItems) ? rs.conclusionItems : [])
      .filter((it) => it && survivingIDs.has(it.claimID) && !badNarrative(it.sub))
      .map((it) => ({ claimID: it.claimID, sub: it.sub ?? "" }));
    const disclosureNotes = (Array.isArray(rs.disclosureNotes) ? rs.disclosureNotes : [])
      .filter((n) => typeof n === "string" && !badNarrative(n));
    if (sections.length > 0) {
      verifiedReport = { sections, conclusionItems, disclosureNotes };
    } else {
      warnings.push("REPORT_STRUCTURE_DROPPED");
    }
  }

  // 叙事字段数字一致性：只允许出现 claims 文本/断言/Ledger 支持的数字
  const allowedNumbers = [];
  for (const metric of metricLedger.values()) {
    allowedNumbers.push(metric.value);
    if (metric.baselineValue != null) allowedNumbers.push(metric.baselineValue);
  }
  for (const claim of claims) {
    allowedNumbers.push(...extractCheckableNumbers(claim.displayText), ...extractCheckableNumbers(claim.summary));
    for (const assertion of claim.metricAssertions ?? []) {
      if (assertion.value != null) allowedNumbers.push(assertion.value);
      if (assertion.baselineValue != null) allowedNumbers.push(assertion.baselineValue);
    }
  }
  allowedNumbers.push(...financeLedgerNumbers);
  const narrativeFields = ["title", "narrativeSummary", "keyInsight"];
  for (const field of narrativeFields) {
    const text = output[field];
    if (typeof text !== "string" || !text.trim()) continue;
    if (containsSelfTalk(text)) {
      warnings.push(`SELF_TALK_NARRATIVE:${field}`);
      output[field] = null;
      continue;
    }
    const badNumbers = extractCheckableNumbers(text).filter((n) => !numberMatchesAllowed(n, allowedNumbers));
    if (badNumbers.length > 0) {
      warnings.push(`NARRATIVE_INCONSISTENT:${field}`);
      output[field] = null;
    }
  }

  return {
    claims,
    droppedClaims: dropped,
    warnings: [...new Set(warnings)],
    title: output.title ?? null,
    narrativeSummary: output.narrativeSummary ?? null,
    keyInsight: output.keyInsight ?? null,
    verifiedReportStructure: verifiedReport,
    emptyClaims: claims.length === 0,
  };
}

export function createCloudAnalysisExecutor({
  taskStore,
  providers,
  route,
  // 周期回放单轮生成使用的 insight 路由（模型/温度与 Agent 循环不同）；
  // 缺省回落 agent_loop 路由（同 provider 时行为一致）
  insightRoute = null,
  // 回放摘要归纳使用的 replayDigest 路由（2026-09-05 摘要云端化）；
  // 缺省回落 insight 路由再回落 agent_loop 路由
  digestRoute = null,
  // 个人情境规划（context_plan）单轮生成路由（2026-09-09 方案 §5.3）：
  // 与端点层 personal_context_planning 同一模型档位/温度/思考档；缺省回落 agent_loop 路由
  contextPlanRoute = null,
  providerRetries = MAX_PROVIDER_RETRIES,
  // 单轮任务（回放/摘要/规划）跨传输重试与输出修复的真实请求总上限
  maxTaskAttempts = MAX_SINGLE_SHOT_ATTEMPTS,
  maxRounds = MAX_LLM_ROUNDS,
  pushNotifier = null,
  // 周期回放（period_replay）任务的额度台账与权益解析：消耗 memoryInsight 池，
  // 预订-提交语义（生成失败自动释放），与端点层同一套真相源。
  quotaLedger = null,
  entitlementResolver = null,
  // token 用量记账（adminLogStore 同接口）：云端任务的 AI 调用此前完全不入
  // ai_call_logs，成本核算存在盲区。purpose 用 cloud_* 前缀与端点侧调用区分。
  aiCallLogger = null,
  // 预算端到端修复（报告理解方案 B02）：{ guard, entitlementStore }。
  // replay_digest 的 provider 请求固定 purpose=agent_loop，入口守卫与包装层
  // 都命不中；worker 在每次真实上游尝试前从任务归属（device_id→权益）恢复
  // 预算主体并显式预留，不依赖已结束的 HTTP 上下文，也不信客户端传参。
  backgroundBudget = null,
  // 问句时间解析员注入点（测试用）：null = 用真解析员；传 stub 可跳过/替换
  injectedQuestionTimeResolver = null,
  // 个人档案通道（2026-11-01）：任务流不经过 /v1/ai/chat/completions 网关，
  // 档案随加密快照上行（snapshot.profileBrief），执行器自行注入同一套边界文案
  profileChannelEnabled = true,
  // 深度报告 C 方案（2026-11-07 设计）：task_type=deep_report 走新引擎；
  // writer/checker 两条路由由 app.js 注入，缺省时该分支直接失败（不静默降级旧引擎）
  deepReportRoutes = null,
  profileBriefMaxBytes = 12 * 1024,
  defaultQuotaMode = "legacy",
  // 时钟可注入：测试用记录型 sleep 统计退避、用可推进的 now 构造「退避期间过期」
  clock = defaultClock(),
  // 调度（D1）：并发上限、每设备上限、租约时长、单任务最多尝试次数
  scheduling = {},
  // 业务事件记录器（C1 契约，由 app.js 注入）：kind 固定 cloud_task，name 用约定枚举；
  // 记录器永不抛错。未注入时不产生事件。
  businessEvents = null,
  log = (...args) => console.log("[cloud-analysis]", ...args),
} = {}) {
  const engine = createCloudAnalysisQueryEngine();
  const provider = providers.get(route.provider);
  // 问句时间解析员（保险二）：客户端词表没命中的时间表达在此确定性解析成
  // 冻结窗，存量旧客户端（无 answerTask）同样受益；故障静默回落不阻塞任务。
  // 可注入 stub（测试里既有用例默认跳过解析员，避免 mock 响应序列错位）。
  const questionTimeResolver = injectedQuestionTimeResolver
    ?? createQuestionTimeResolver({ provider, route });
  if (!provider) {
    throw new Error(`CLOUD_ANALYSIS_PROVIDER_MISSING: ${route.provider}`);
  }

  // 个人档案通道：各任务流手工组装 provider 消息，不能只取
  // injectServerPrompt 产物的 messages[0]——那会静默丢掉档案消息。
  // 统一在此拆出「主 system + 档案 system」，由各任务流按自己的消息形状拼接。
  function splitSystemMessages(systemPrompted) {
    const main = systemPrompted.messages[0]?.content ?? "";
    const profile = systemPrompted.messages[1]?.role === "system"
      ? systemPrompted.messages[1].content
      : null;
    return { main, profile };
  }
  function profileChannelOptions(profileBrief) {
    return {
      profileBrief,
      profileChannelEnabled,
      profileBriefMaxBytes,
    };
  }

  // 工具结果统一为 iOS HoloDataToolResult 同构信封（错误也走 error 字段），
  // 模型按提示词约定解析，不出现自造结构。
  // 工具参数行为日志（2026-09-21 时间过滤静默失效事故补件）：故障时只有参数
  // 摘要才有第一手证据（当轮 ai_call_logs 不存请求体、任务内容端到端加密）。
  // 隐私边界（A1 收口，2026-12-19）：只记结构——数据源名、聚合与筛选的字段名和
  // 操作符、时间窗/基线是否带了；不记筛选值、时间值与固定查询名（可能是用户数据关键词）。
  function describeToolRequest(request) {
    const plan = request.dynamicPlan ?? request.parameters?.dynamicPlan;
    if (plan) {
      const aggs = (plan.aggregations ?? []).map((a) => a.operation).join("/") || "-";
      const filters = (plan.filters ?? []).map((f) => `${f.field}:${f.operation}`).join(",") || "-";
      return `source=${plan.source} aggs=${aggs} filters=${filters} timeRange=${plan.timeRange ? "set" : "none"} baseline=${plan.baseline ? "set" : "none"}`;
    }
    if (request.tool === "snapshot_rows") {
      const params = request.parameters ?? {};
      // parameters 非 dynamicPlan 的值经 validateAgentLoopContent 规范化全是字符串
      // （与引擎 normalizeRowsPlan 同一协议），filters 到此已是 JSON 字符串
      let rawFilters = params.filters;
      if (typeof rawFilters === "string") {
        try { rawFilters = JSON.parse(rawFilters); } catch { rawFilters = []; }
      }
      const filters = (Array.isArray(rawFilters) ? rawFilters : [])
        .map((f) => `${f.field}:${f.operation}`).join(",") || "-";
      return `source=${params.source} filters=${filters} sortBy=${params.sortBy ?? "-"} limit=${params.limit ?? "-"}`;
    }
    return `queryKind=${request.query === "dynamic_query" ? "dynamic_query" : "static"}`;
  }

  /** 任务窗默认值护栏（2026-09-24「问近一周答 180 天」根治补件）：
   * 模型不带 timeRange 时查询引擎按「无窗口=不过滤」全窗执行，主查询会越过
   * 用户问句范围（实锤：问「最近一周」8 轮查询 timeRange 全 null，答成 180 天）。
   * 这里把缺省窗口默认到冻结任务窗——只做默认不做硬夹紧：模型显式传的更宽
   * 窗口（个人基线需要多期常态，v21 契约）保持尊重，并在工具结果 warning 里
   * 告知模型被默认过滤了、需要宽窗时须显式声明。 */
  function clampPlanToTaskWindow(plan, taskWindow, logContext = null) {
    if (!taskWindow || plan.timeRange != null) return { plan, defaulted: false };
    return {
      plan: {
        ...plan,
        timeRange: {
          start: Math.floor(taskWindow.startMs / 1000),
          end: Math.floor(taskWindow.endMs / 1000),
        },
      },
      defaulted: true,
    };
  }

  function executeToolRequests(toolRequests, snapshot, logContext = null, taskWindow = null) {
    return toolRequests.map((request) => {
      const id = request.id ?? "tool";
      const tool = request.tool;
      log(`工具参数 taskId=${logContext?.taskId ?? "-"} round=${logContext?.round ?? "-"} tool=${tool} ${describeToolRequest(request)}`);
      const envelope = (fields) => ({ toolRequestID: id, tool, coverage: null, warnings: [], ...fields });
      try {
        if (tool === "snapshot_rows") {
          // 行明细取样：parameters 整体即取样计划（source/filters/sortBy/sortDirection/limit）
          return engine.sampleRows(request.parameters ?? {}, snapshot, { toolRequestID: id, tool });
        }
        // validateAgentLoopContent 会把 parameters.dynamicPlan 规范化提升到请求顶层；两种位置都接受
        const rawPlan = request.dynamicPlan ?? request.parameters?.dynamicPlan;
        if (rawPlan) {
          const { plan: clampedPlan, defaulted } = clampPlanToTaskWindow(rawPlan, taskWindow, logContext);
          if (defaulted) {
            log(`timeRange缺省→任务窗默认 taskId=${logContext?.taskId ?? "-"} round=${logContext?.round ?? "-"} tool=${tool}`);
          }
          const result = engine.execute(clampedPlan, snapshot, { toolRequestID: id, tool });
          if (defaulted) {
            (result.warnings ??= []).push(
              `TIME_RANGE_DEFAULTED_TO_TASK：请求未带 timeRange，已按任务主范围过滤；如需更长窗口（如个人基线多期常态）请显式传 timeRange`
            );
          }
          return result;
        }
        const statics = snapshot?.statics ?? {};
        if (Object.prototype.hasOwnProperty.call(statics, tool)) {
          return envelope({ status: "success", metrics: [], events: [], result: statics[tool] });
        }
        if (request.query === "dynamic_query") {
          return envelope({
            status: "error",
            metrics: [],
            events: [],
            error: { code: "INVALID_PLAN", message: "dynamic_query 缺少 dynamicPlan", recoverable: true },
          });
        }
        return envelope({
          status: "error",
          metrics: [],
          events: [],
          error: {
            code: "NOT_SUPPORTED_BY_CLOUD",
            message: `固定 query「${request.query}」未在快照中预取；请改用 dynamic_query+dynamicPlan，或使用静态块 ${Object.keys(statics).join("、 ") || "（无）"}`,
            recoverable: true,
          },
        });
      } catch (error) {
        return envelope({
          status: "error",
          metrics: [],
          events: [],
          error: { code: "TOOL_ERROR", message: String(error?.message ?? error), recoverable: true },
        });
      }
    });
  }

  /**
   * 路由解析（A2 根因修复，2026-12-19）：每次调用先由「本次任务实际使用的路由」解析出
   * 唯一一组 { 客户端, 供应商, 模型, 参数 }，请求、日志、预算全部用这一份结果。
   * 此前客户端在执行器创建时就按基础路由固定：回放/摘要/规划换的只是日志里的模型名，
   * 请求照样发给基础路由的供应商——线上「日志写 qwen、DeepSeek 收到 qwen3.7-flash」即此。
   * 合法缺省链由调用方传入已回退好的路由；到这一层仍不完整（未注册/缺模型）就是配置
   * 错误：不外发、不猜厂商换通道，返回受控错误。
   */
  function resolveRoute(routeRef, stage) {
    if (!routeRef || typeof routeRef !== "object") {
      throw new CloudTaskError("CLOUD_ROUTE_MISSING", "模型通道未配置");
    }
    const { provider: providerName, model } = routeRef;
    if (typeof providerName !== "string" || !providerName || typeof model !== "string" || !model) {
      throw new CloudTaskError("CLOUD_ROUTE_INVALID", "模型通道配置不完整");
    }
    const client = providers.get(providerName);
    if (!client || typeof client.complete !== "function") {
      throw new CloudTaskError("CLOUD_ANALYSIS_PROVIDER_MISSING", "模型通道未注册");
    }
    return {
      stage,
      client,
      provider: providerName,
      model,
      temperature: routeRef.temperature,
      maxTokens: routeRef.maxTokens,
      reasoningEffort: routeRef.reasoningEffort,
      timeoutMs: routeRef.timeoutMs ?? null,
    };
  }

  /** 任务此刻的执行资格：行还在、仍是 running、未过期 */
  function taskState(taskId) {
    const row = taskStore.get(taskId);
    if (!row) return "cancelled";
    if (row.status !== "running") return "not_running";
    if (row.expires_at_ms <= clock.now()) return "expired";
    return "live";
  }

  /** 任务已失去资格就停下（取消/过期后不再为它付钱、不写结果）；返回当前任务行 */
  function ensureLive(taskId, signal = null, generation = undefined) {
    if (signal?.aborted) throw new TaskStopped("aborted");
    const row = taskStore.get(taskId);
    const state = !row ? "cancelled" : (row.status !== "running" ? "not_running" : (row.expires_at_ms <= clock.now() ? "expired" : "live"));
    if (state !== "live") throw new TaskStopped(state);
    // 领取代次复核：租约失效被新代次接管后，旧执行者即使信号尚未被中止也不得再付费调用或写入
    if (generation != null && row.claim_generation !== generation) throw new TaskStopped("not_running");
    return row;
  }

  /** 消息文本总长度（字符数）：日志里只记这个数，不记内容 */
  function contentLengthOf(messages) {
    let total = 0;
    for (const message of messages) {
      if (typeof message?.content === "string") total += message.content.length;
    }
    return total;
  }

  /** 业务事件（C1）：只带任务号、类型、受控枚举与计数，不含任何用户内容 */
  const note = (event) => businessEvents?.record({ kind: "cloud_task", ...event });

  /** 事件公共字段：attempt = 本次执行已真实发出的上游请求数，durationMs = 本次执行已用时间 */
  function eventBase(ctx) {
    return {
      taskId: ctx.taskId,
      taskType: ctx.task.task_type ?? null,
      attempt: ctx.upstreamAttempts,
      durationMs: Math.max(clock.now() - ctx.startedAt, 0),
    };
  }

  /** 累计一次成功响应的 Token 用量；上游未返回 usage 的尝试不计入（未知用量不伪造为零） */
  function accumulateUsage(ctx, response) {
    const usage = response?.usage;
    if (Number.isSafeInteger(usage?.prompt_tokens) && usage.prompt_tokens >= 0) ctx.promptTokens += usage.prompt_tokens;
    if (Number.isSafeInteger(usage?.completion_tokens) && usage.completion_tokens >= 0) ctx.completionTokens += usage.completion_tokens;
  }

  /** 失败的安全摘要：外部错误只取受控枚举与状态，自己的受控错误取 code */
  function failureSummary(error) {
    if (error instanceof CloudTaskError) return { code: error.code };
    if (error instanceof TaskStopped) return { code: `TASK_STOPPED_${String(error.state).toUpperCase()}` };
    return describeUpstreamFailure(error);
  }

  /**
   * 失败后要不要重发、等多久：
   * - 带分类元数据的上游错误按类别：确定性拒绝/鉴权失败/客户端中止 → 不重发；
   *   限流 → 服务端要求的等待在允许范围内才重发；超时 → 重发（次数另计上限）；
   *   其余临时错误 → 退避重发。
   * - 其他网关错误（预算拒绝、输入过大等受控拒绝）与执行器自己的受控失败 → 不重发。
   * - 未带分类的普通错误（自定义供应商实现抛出的网络错误等）按临时错误处理，
   *   维持此前「有界重试」的行为。
   */
  function retryDecision(error, attempt) {
    const stop = { retry: false, waitMs: null, timeout: false };
    if (error?.failureClass) {
      switch (error.failureClass) {
        case "rate_limited": {
          const waitMs = error.retryAfterMs ?? RETRY_BACKOFF_BASE_MS;
          return waitMs <= MAX_RATE_LIMIT_WAIT_MS
            ? { retry: true, waitMs, timeout: false }
            : stop;
        }
        case "timeout":
          return { retry: true, waitMs: backoffMsFor(attempt), timeout: true };
        case "transient":
        case "network":
        case "malformed_response":
          return { retry: true, waitMs: backoffMsFor(attempt), timeout: false };
        default:
          return stop;
      }
    }
    if (error instanceof GatewayError || error instanceof CloudTaskError) return stop;
    return { retry: true, waitMs: backoffMsFor(attempt), timeout: false };
  }

  /** 超时属于「已发出、结果不明」的补发：最多补 1 次，超过即停 */
  function capTimeoutRetry(decision, timeoutRetries) {
    return decision.timeout && timeoutRetries >= MAX_TIMEOUT_RETRIES
      ? { retry: false, waitMs: null, timeout: false }
      : decision;
  }

  /** 任务级总预算下此刻还能给一次模型调用的毫秒数；无预算的任务返回 null。
   *  deadline.at 已扣除收尾预留（且不超过任务到期），这里不再重复扣 */
  function remainingCallMs(ctx) {
    if (!ctx.deadline) return null;
    return ctx.deadline.at - clock.now();
  }

  /**
   * 执行一次逻辑模型调用（round = 第几轮逻辑调用）。每个真实尝试独立走完：
   * 任务资格检查 → 后台预算预留 → 记一行调用日志 → 发请求 → 按用量结算；
   * 失败后按类别决定是否重发。重发前再查一次资格——取消/过期后不再付第二次钱；
   * 最后一次失败后不再空等。
   */
  async function callRoute({ ctx, round, messages, routeRef, logPurpose, responseFormat = undefined, budgetHook = null }) {
    const resolved = resolveRoute(routeRef, logPurpose);
    let lastError = null;
    let timeoutRetries = 0;

    for (let attempt = 1; ; attempt += 1) {
      ensureLive(ctx.taskId, ctx.signal, ctx.generation);
      const remainingMs = remainingCallMs(ctx);
      if (remainingMs !== null && remainingMs < ctx.deadline.minCallMs) {
        // 任务到期前已不够一次最短调用（或执行预算用尽）：零外发，按到期收尾——销毁输入、释放额度
        throw new TaskStopped(ensureLive(ctx.taskId, ctx.signal).expires_at_ms <= clock.now() + ctx.deadline.reserveMs ? "expired" : "deadline");
      }
      if (attempt > providerRetries || (ctx.budget && !ctx.budget.take())) {
        throw lastError ?? new CloudTaskError("CLOUD_ATTEMPTS_EXHAUSTED", "模型调用次数已达上限");
      }

      // 预算拒绝在这里抛出：请求尚未发出，不记调用日志、不重发
      let reservationId = null;
      if (budgetHook) reservationId = budgetHook.reserve(messages, resolved);
      const logId = aiCallLogger
        ? aiCallLogger.startAiCall({
            deviceId: ctx.deviceId,
            purpose: logPurpose,
            provider: resolved.provider,
            model: resolved.model,
            stream: false,
            // 只记元数据（字段名与 admin/aiCallLogProjection 的请求白名单对齐）：
            // 一次性任务追踪号、条数、输入长度、参数、轮次与尝试序号；不含任何消息内容
            request: {
              taskId: ctx.taskId,
              messageCount: messages.length,
              contentLength: contentLengthOf(messages),
              maxTokens: resolved.maxTokens,
              temperature: resolved.temperature,
              responseFormat: responseFormat?.type ?? null,
              round,
              attempt,
            },
          })
        : null;

      let response = null;
      let failure = null;
      try {
        // 预留续期：长任务执行途中不让用户预留被当作过期清掉
        if (ctx.reservation && typeof quotaLedger.touch === "function") quotaLedger.touch(ctx.reservation);
        // 业务事件（C1）：每次真实上游请求一条，尝试序号在任务内递增
        ctx.upstreamAttempts += 1;
        note({ ...eventBase(ctx), name: "upstream_attempt", attempt: ctx.upstreamAttempts, stage: logPurpose });
        // 与中止信号赛跑：关停或租约失效时即刻结束等待，不依赖供应商客户端是否响应中止
        response = await raceAbort(resolved.client.complete({
          purpose: PROVIDER_REQUEST_PURPOSE,
          messages,
          stream: false,
          model: resolved.model,
          temperature: resolved.temperature,
          maxTokens: resolved.maxTokens,
          reasoningEffort: resolved.reasoningEffort,
          // 单次调用时限 = 路由时限与任务剩余时间取较小值；剩余时间覆盖到读完正文
          ...(remainingMs !== null
            ? { timeoutMs: Math.max(Math.min(resolved.timeoutMs ?? Infinity, remainingMs), 1) }
            : (resolved.timeoutMs ? { timeoutMs: resolved.timeoutMs } : {})),
          ...(responseFormat ? { responseFormat } : {}),
          ...(ctx.signal ? { clientSignal: ctx.signal } : {}),
        }), ctx.signal);
      } catch (error) {
        failure = error;
      } finally {
        // 缺 usage 沿用守卫的保守口径（保留全额预留），不视为免费
        if (reservationId !== null) budgetHook.settle(reservationId, response?.usage);
      }

      if (logId) {
        aiCallLogger.finishAiCall(logId, failure
          ? { status: "error", response: null, error: { ...failureSummary(failure), attempt } }
          : { status: "success", response: null, usage: response?.usage ?? null });
      }
      if (!failure) {
        accumulateUsage(ctx, response);
        // 上游成功返回后、调用方写任何东西之前再查一次资格：租约失效的旧执行者不得继续往下写
        ensureLive(ctx.taskId, ctx.signal, ctx.generation);
        return response;
      }
      // 被中止（关停 / 租约失效）不是上游失败：不重试，直接交给统一收尾
      if (failure instanceof TaskStopped) throw failure;

      lastError = failure;
      const summary = failureSummary(failure);
      let decision = capTimeoutRetry(retryDecision(failure, attempt), timeoutRetries);
      // 任务级总预算内：超时 = 结果未知，不再盲发；等完退避剩余不够再发一次也不发
      const remainingAfterMs = remainingCallMs(ctx);
      if (decision.retry && remainingAfterMs !== null
          && (decision.timeout || remainingAfterMs < decision.waitMs + ctx.deadline.minCallMs)) {
        decision = { retry: false, waitMs: null, timeout: false };
      }
      // 没有下一次机会（传输尝试或任务预算已用尽）就不等了，直接返回最后一次失败
      const canRetry = decision.retry && attempt < providerRetries && (!ctx.budget || ctx.budget.hasRoom());
      log(`调用失败 taskId=${ctx.taskId} purpose=${logPurpose} provider=${resolved.provider} model=${resolved.model} round=${round} attempt=${attempt} code=${summary.code} upstreamStatus=${summary.upstreamStatus ?? "-"} failureClass=${summary.failureClass ?? "-"} next=${canRetry ? "retry" : "stop"}`);
      if (!canRetry) {
        // 最后一次失败：任务此刻若已取消/过期/被接管，按中止收尾（不计失败、不写终态），
        // 迟到的失败不得覆盖任务的真实状态
        ensureLive(ctx.taskId, ctx.signal, ctx.generation);
        throw failure;
      }

      // 重发前：任务已被取消/过期，或等完这段退避任务就过期 → 不等不重发
      const live = ensureLive(ctx.taskId, ctx.signal, ctx.generation);
      if (live.expires_at_ms <= clock.now() + decision.waitMs) throw new TaskStopped("expired");
      await clock.sleep(decision.waitMs, ctx.signal);
      ensureLive(ctx.taskId, ctx.signal, ctx.generation);
      if (decision.timeout) timeoutRetries += 1;
    }
  }

  /**
   * 完成推送（fire-and-forget）：文案随任务类型；失败只记日志不影响任务终态。
   * payload 带 category + {taskId, taskType}（iOS 点通知据此直达相应结果，
   * 2026-09-24 修复「点推送只回到上次页面」）。只在结果与额度都已落定之后才发：
   * 通知失败不回滚结果，客户端靠轮询补取。
   */
  function pushTaskCompleted(deviceId, { title, body, taskId, taskType }) {
    if (!pushNotifier) return;
    try {
      pushNotifier.notifyTaskCompleted(deviceId, {
        title,
        body,
        category: "CLOUD_ANALYSIS_DONE",
        custom: { taskId, taskType },
      }).catch((error) => {
        log(`完成推送发送失败 taskId=${taskId} ${describeError(error)}`);
      });
    } catch (error) {
      // 推送方同步抛错同样不影响已提交的结果
      log(`完成推送发送失败 taskId=${taskId} ${describeError(error)}`);
    }
  }

  // —— 额度与收尾：五类任务共用同一套「预订—提交/释放」与终态落库 ——

  /**
   * 预订用户额度：按业务任务计一次，不按网络尝试计（后台供应商成本另有一本账）。
   * 额度不足 → 受控失败，此时模型一次都不会被调用。
   */
  function reserveUserQuota(ctx, denialText) {
    if (!quotaLedger || !entitlementResolver) return;
    const { quotaType, actionId } = quotaIdentityFor(ctx.task.task_type, ctx.taskId);
    ctx.reservation = taskStore.transaction(() => {
      const entitlement = entitlementResolver.resolve(ctx.task.device_id, ctx.task.sharing_generation);
      ctx.quotaSubjectAtReserve = entitlement.usageSubjectId;
      const row = ensureLive(ctx.taskId, ctx.signal, ctx.generation);
      if (ctx.generation != null && row.claim_generation !== ctx.generation) throw new TaskStopped("not_running");
      const saved = taskStore.quotaIdentity?.(row);
      const evidence = quotaLedger.findByAction?.({ actionId, quotaType }) ?? [];
      const prior = evidence[0];
      if (evidence.length > 1 || prior?.status === "committed") {
        throw new CloudTaskError("QUOTA_STATE_REVIEW", "此任务的额度状态需要核对，暂未执行");
      }
      // 兼容旧版只有台账的任务，先还原原主体、周期与金额，再尝试预留。
      const original = saved ?? (prior && {
        subjectId: prior.subject_id, tier: prior.tier, quotaType, actionId,
        mode: prior.quota_type === QUOTA_TYPES.credits ? "credits" : "legacy",
        periodKey: prior.period_key, cost: prior.cost,
      });
      // 已存在的预留由本代次接管。身份不符时，失败收尾应释放旧预留，不能扣新账号。
      if (prior && original) ctx.reservation = original;
      if (original && (original.subjectId !== entitlement.usageSubjectId || original.mode !== ctx.quotaMode ||
          (prior && (original.periodKey !== prior.period_key || original.subjectId !== prior.subject_id)))) {
        throw new CloudTaskError("QUOTA_STATE_REVIEW", "会员归属已变化，请重新发起任务");
      }
      const attempt = quotaLedger.reserve(original ?? {
        subjectId: entitlement.usageSubjectId, tier: entitlement.tier, quotaType, actionId, mode: ctx.quotaMode,
      }, { originalPeriod: original?.periodKey });
      if (!attempt.allowed) {
        throw new CloudTaskError("QUOTA_EXCEEDED", attempt.userMessage ?? denialText);
      }
      if (!saved && attempt.periodKey) taskStore.rememberQuotaIdentity?.(ctx.taskId, ctx.generation, attempt);
      return attempt;
    });
    ctx.billing = "reserved";
  }

  /** 额度释放不得影响任务终态落库：释放失败只记日志，绝不向上抛 */
  function releaseReservation(ctx) {
    if (!ctx.reservation) return;
    // 迟到的旧执行者不得释放接管者共用的预留。
    const current = taskStore.get(ctx.taskId);
    if (current && ctx.generation != null && current.claim_generation !== ctx.generation) return;
    const reservation = ctx.reservation;
    ctx.reservation = null;
    ctx.billing = "released";
    try {
      quotaLedger.release(reservation);
    } catch (error) {
      log(`额度释放失败（已忽略，任务照常落终态） taskId=${ctx.taskId} ${describeError(error)}`);
    }
  }

  /**
   * 成功收尾：落库前再确认任务仍有资格 → 结果落库与会员额度提交在同一笔短事务里
   * （同成同败，崩溃不会出现「有结果没扣费」或「扣了费没结果」）→ 推送。
   * 带代次的提交：租约过期后被重新领取的任务，旧执行者迟到也写不进结果。
   */
  function commitResult(ctx, result, { push = null, afterPersist = null } = {}) {
    ensureLive(ctx.taskId, ctx.signal, ctx.generation);
    taskStore.transaction(() => {
      if (ctx.reservation && entitlementResolver.resolve(ctx.task.device_id, ctx.task.sharing_generation)
          .usageSubjectId !== ctx.quotaSubjectAtReserve) {
        throw new CloudTaskError("QUOTA_STATE_REVIEW", "会员归属已变化，请重新发起任务");
      }
      if (!taskStore.complete({ id: ctx.taskId, result, now: clock.now(), generation: ctx.generation ?? null })) {
        throw new TaskStopped(taskState(ctx.taskId));
      }
      settleReservation(ctx);
    });
    // 整个事务提交后才丢弃预留；任一步失败均交给失败路径释放。
    ctx.reservation = null;
    // 事务已提交：之后的收尾（阶段推进、事件、推送）失败都不改变「已完成」的事实
    try {
      afterPersist?.();
    } catch (error) {
      log(`完成后阶段推进失败（结果已落库） taskId=${ctx.taskId} ${describeError(error)}`);
    }
    note({
      ...eventBase(ctx),
      name: "completed",
      billingStatus: ctx.billing,
      promptTokens: ctx.promptTokens,
      completionTokens: ctx.completionTokens,
    });
    if (push) pushTaskCompleted(ctx.deviceId, { ...push, taskId: ctx.taskId });
    return "completed";
  }

  /**
   * 会员额度提交并核对是否真的提交了（D1）。预留可能在执行途中被当作过期清理
   * （预留保留期 15 分钟）：先按原预留提交；更新 0 行就按原身份补结算，
   * 额度不够则回滚结果，禁止推送成功。
   */
  function settleReservation(ctx) {
    const reservation = ctx.reservation;
    if (!reservation) return "none";
    let status;
    if (typeof quotaLedger.commitChecked !== "function") {
      // 台账实现未提供带核对的提交（测试替身）：沿用直接提交
      quotaLedger.commit(reservation);
      status = "committed";
    } else if (quotaLedger.commitChecked(reservation).committed) {
      status = "committed";
    } else {
      const recovered = quotaLedger.settleMissing(reservation);
      if (!recovered.settled) {
        throw new CloudTaskError("QUOTA_UNSETTLED", "额度未能完成结算，请稍后重试");
      }
      status = "re_settled";
      log(`额度补结算 taskId=${ctx.taskId} reason=reservation_lost status=${status}`);
    }
    ctx.billing = status;
    return status;
  }

  /** 失败原因（加密落库、只回给任务所属设备）：自己的受控错误给用户文案，外部错误只给错误码 */
  function describeForUser(ctx, error) {
    if (ctx.describeFailure) {
      const text = ctx.describeFailure(error);
      if (text) return text;
    }
    if (error instanceof CloudTaskError) {
      return error.message === error.code ? error.code : `${error.message}（${error.code}）`;
    }
    if (error instanceof GatewayError) return error.code;
    return error?.code ?? error?.name ?? "UPSTREAM_ERROR";
  }

  /**
   * 失败/中止收尾：释放本任务尚未提交的用户预留（已发生的上游成本独立记账，不在此回滚）。
   * 取消/过期不写失败态——取消的行已被删除；过期的行销毁输入后交 7 天清理。
   */
  function finalizeFailure(ctx, error) {
    releaseReservation(ctx);
    if (error instanceof TaskStopped) {
      try {
        if (error.state === "expired" && !taskStore.abandon(ctx.taskId, { generation: ctx.generation, now: clock.now() })) {
          return taskStore.get(ctx.taskId)?.status ?? "missing";
        }
      } catch (storeError) {
        log(`任务中止处理失败 taskId=${ctx.taskId} state=${error.state} ${describeError(storeError)}`);
      }
      log(`任务中止 taskId=${ctx.taskId} state=${error.state}`);
      // 用户取消 → cancelled；执行中过期 → expired；被中止或已被别的代次接管 → discarded
      const name = error.state === "cancelled" ? "cancelled" : (error.state === "expired" ? "expired" : "discarded");
      // 执行预算用尽（任务本身未到期）：以明确失败落库并释放额度，而不是留下一条永远等待的行
      if (error.state === "deadline") {
        taskStore.fail({ id: ctx.taskId, reason: `${ctx.failurePrefix}：本次生成用时过长，额度已退回，请稍后重试`, now: clock.now(), generation: ctx.generation ?? null });
        note({ ...eventBase(ctx), name: "failed", reason: "REPLAY_DEADLINE_EXCEEDED", billingStatus: ctx.billing });
        return "failed";
      }
      note({ ...eventBase(ctx), name, reason: failureSummary(error).code, billingStatus: ctx.billing });
      return error.state === "not_running" ? (taskStore.get(ctx.taskId)?.status ?? "missing") : error.state;
    }
    const reason = `${ctx.failurePrefix}：${describeForUser(ctx, error)}`;
    try {
      // 带代次的失败落库：租约失效的旧执行者改不了任务状态
      taskStore.fail({ id: ctx.taskId, reason, now: clock.now(), generation: ctx.generation ?? null });
      ctx.onFailure?.();
    } catch (storeError) {
      log(`fail 落库失败 taskId=${ctx.taskId} ${describeError(storeError)}`);
    }
    const code = failureSummary(error).code;
    log(`任务失败 taskId=${ctx.taskId} code=${code}`);
    note({ ...eventBase(ctx), name: "failed", reason: code, billingStatus: ctx.billing });
    return "failed";
  }

  /**
   * 周期回放（period_replay）：单轮生成。
   * - 素材 = iOS 聚合的回放上下文 JSON（复用快照密文列，含健康摘要——2026-09-01
   *   东林拍板方案 C：健康数据允许随回放任务上云，即焚语义不变）
   * - 生成走 insight 路由（缺省回落基础路由）；客户端、模型、参数、日志同源于该路由
   * - 额度消耗 memoryInsight 池：预订-提交，失败自动释放
   * - 输出先校验再交付：不合格最多修复 1 次；修复与传输重试共用 3 次真实请求预算
   * - 结果只轻校验（非空文本 + 洞察结构），MemoryInsight 完整 schema 以 iOS 解析器为真相源
   */
  async function runPeriodReplay(ctx) {
    ctx.describeFailure = (error) => (error instanceof CloudTaskError && error.code === "CLOUD_DEADLINE_EXCEEDED"
      ? "本次生成用时过长，额度已退回，请稍后重试"
      : null);
    const { taskId, task } = ctx;
    ctx.failurePrefix = "云端回放生成失败";
    const contextJSON = typeof task.snapshot === "string" ? task.snapshot.trim() : "";
    if (!contextJSON) throw new CloudTaskError("REPLAY_MATERIAL_MISSING", "回放素材缺失或为空");

    // 个人档案通道：回放快照（context JSON）根字段 profileBrief 随密文上行
    let replayProfileBrief = null;
    // 输出预算按周期档位分档（口径见 config.insightMaxTokensFor）：
    // 素材里的 periodType 是分档依据（快照由 iOS 组装，字段可信）。
    let periodType = null;
    let healthAvailable = false;
    let allowedNumbers = null;
    try {
      const parsedContext = JSON.parse(contextJSON);
      replayProfileBrief = parsedContext?.profileBrief ?? null;
      periodType = parsedContext?.periodType ?? null;
      // 健康素材是否可用：与提示词「健康全空不生成健康卡」同口径；无素材时的健康卡按编造拒绝
      // 真实形态是对象 { kind, … }；只有 fullyAvailable / partiallyAvailable 才算有健康数据
      healthAvailable = healthDataAvailable(parsedContext?.health);
      allowedNumbers = extractAllowedNumbersFromMaterial(parsedContext);
    } catch {
      // 素材不是合法 JSON：按无档案、未知周期处理
    }
    const baseReplayRoute = insightRoute ?? route;
    const replayRoute = baseReplayRoute
      ? { ...baseReplayRoute, maxTokens: insightMaxTokensFor(periodType, baseReplayRoute.maxTokens) }
      : null;

    const recordReplayStep = (stepId, status, detail = null) => {
      if (typeof taskStore.recordStageStep === "function") {
        taskStore.recordStageStep(taskId, { stepId, status, detail, now: clock.now() });
      }
    };
    reserveUserQuota(ctx, "洞察额度已用完");
    ctx.budget = createAttemptBudget(maxTaskAttempts);

    recordReplayStep("read_memory", "running");
    recordReplayStep("read_memory", "done", replayProfileBrief ? "已加载个人档案与周期素材" : "已加载周期素材");
    const systemPrompted = injectServerPrompt("insight", [
      { role: "user", content: contextJSON },
    ], profileChannelOptions(replayProfileBrief));
    const replayMessages = splitSystemMessages(systemPrompted);
    const replayRequestMessages = [
      { role: "system", content: replayMessages.main },
      ...(replayMessages.profile ? [{ role: "system", content: replayMessages.profile }] : []),
      { role: "user", content: contextJSON },
    ];
    // 完成前先校验输出可用（2026-12-04 洞察可信度方案 M1）：不合格重试 1 次，
    // 仍不合格则失败 → 释放额度，用户不被扣、也不会拿到坏结果。
    // 每次调用前 callRoute 都会复查任务资格：修复轮之前被取消就不再付第二次钱。
    // 任务级总预算：不得超过任务到期时间；每轮开始前、每次重发前都按剩余时间裁决
    const taskRow = taskStore.get(taskId);
    ctx.deadline = {
      // 取执行预算与任务剩余时间的较小值，收尾时间只扣一次。临近到期、剩余不足一次最短调用的任务
      // 零外发并以明确失败收尾（额度释放）——不强行延长期限去发一个读不完的请求
      at: Math.min(
        ctx.startedAt + REPLAY_TOTAL_BUDGET_MS - DEADLINE_RESERVE_MS,
        (taskRow?.expires_at_ms ?? Infinity) - DEADLINE_RESERVE_MS,
      ),
      reserveMs: DEADLINE_RESERVE_MS,
      minCallMs: DEADLINE_MIN_CALL_MS,
    };
    let content = "";
    let verdict = { ok: false, reason: "empty" };
    let requestMessages = replayRequestMessages;
    for (let round = 1; round <= REPLAY_OUTPUT_MAX_ATTEMPTS; round += 1) {
      recordReplayStep("deep_analysis", "running", round > 1 ? "正在优化回放表达" : null);
      const response = await callRoute({
        ctx,
        round,
        messages: requestMessages,
        routeRef: replayRoute,
        logPurpose: "cloud_period_replay",
      });
      content = response?.choices?.[0]?.message?.content ?? "";
      recordReplayStep("deep_analysis", "done");
      recordReplayStep("verify_facts", "running");
      verdict = checkInsightOutput(content, { healthAvailable, allowedNumbers });
      if (verdict.ok) {
        content = verdict.output;
        recordReplayStep("verify_facts", "done", "回放内容与格式校验通过");
        note({ ...eventBase(ctx), name: "validated", stage: "cloud_period_replay" });
        break;
      }
      // 受控原因（不含模型原文）：首次输出为什么没有交付
      note({
        ...eventBase(ctx),
        name: "rejected",
        stage: "cloud_period_replay",
        reason: verdict.detail ? `${verdict.reason}.${verdict.detail}` : verdict.reason,
      });
      // 只对明确可修的输出问题修复一次；修复消息带上白名单原因与结构要求，与首次请求不同。
      // 剩余时间不够、或原因不可修（上游失败等）→ 不再付费调用。
      const instruction = insightRepairInstruction(verdict);
      const remainingMs = remainingCallMs(ctx);
      if (!instruction || remainingMs < ctx.deadline.minCallMs) {
        log(`回放输出不可用且不再修复 taskId=${taskId} round=${round} reason=${verdict.reason} detail=${verdict.detail ?? "-"} remainingMs=${remainingMs} repairable=${Boolean(instruction)}`);
        break;
      }
      requestMessages = [...replayRequestMessages, { role: "user", content: REPAIR_PREAMBLE + instruction }];
      log(`回放输出不可用 taskId=${taskId} round=${round} reason=${verdict.reason} detail=${verdict.detail ?? "-"} 进入一次修复`);
    }
    if (!verdict.ok) {
      throw new CloudTaskError(
        verdict.reason === "empty" ? "REPLAY_OUTPUT_EMPTY" : "REPLAY_OUTPUT_INVALID",
        verdict.reason === "empty" ? "回放生成为空输出" : "回放输出格式不合规，已自动重试仍失败",
      );
    }
    recordReplayStep("finalize_report", "running");
    const result = {
      kind: "period_replay",
      output: content,
      completedAt: new Date().toISOString(),
      engine: "cloud-m2a-replay",
    };
    recordReplayStep("finalize_report", "done");
    const status = commitResult(ctx, JSON.stringify(result), {
      push: { title: "回放已生成", body: "点按查看这段时光的回顾", taskType: "period_replay" },
    });
    log(`回放任务完成 taskId=${taskId} chars=${content.length}`);
    return status;
  }

  /**
   * 个人情境规划（context_plan）：单轮生成（2026-09-09 一致性与可信交互方案 §5.3）。
   * - 素材 = iOS 检索后组装的 planPrompt 全文（复用快照密文列；即焚语义与深度分析一致）
   * - 生成走 personal_context_planning 路由（缺省回落基础路由）；结构校验仍以 iOS 端
   *   HoloContextPlanDraftParser/Validator 为真相源
   * - 额度消耗 chat 池（与同步路径同一池）：预订-提交，失败自动释放
   * - 阶段推进写 stage 列（cloudPlanning→draftReady/failed），revision 服务端单调
   */
  async function runContextPlan(ctx) {
    const { taskId, task } = ctx;
    // 规划任务的阶段流有自己的失败态：任务落 failed 时 stage 同步置 failed
    ctx.failurePrefix = "云端规划生成失败";
    ctx.onFailure = () => taskStore.updateStage(taskId, { stage: "failed", now: clock.now() });
    // 快照列是 JSON 对象（上传路由强制），prompt 在 .prompt 字段；
    // profileBrief（个人档案通道）与 prompt 平级上行
    let prompt = "";
    let contextPlanProfileBrief = null;
    if (typeof task.snapshot === "string") {
      try {
        const parsedSnapshot = JSON.parse(task.snapshot);
        prompt = String(parsedSnapshot?.prompt ?? "").trim();
        contextPlanProfileBrief = parsedSnapshot?.profileBrief ?? null;
      } catch {
        prompt = task.snapshot.trim();
      }
    }
    if (!prompt) {
      // 只记类型与长度，不记素材内容
      log(`规划 prompt 为空 taskId=${taskId} snapshotType=${typeof task.snapshot} snapshotLength=${typeof task.snapshot === "string" ? task.snapshot.length : -1}`);
      throw new CloudTaskError("PLAN_PROMPT_MISSING", "规划请求缺失或为空");
    }
    taskStore.updateStage(taskId, { stage: "cloudPlanning", now: clock.now() });
    reserveUserQuota(ctx, "AI 额度已用完");
    ctx.budget = createAttemptBudget(maxTaskAttempts);

    const systemPrompted = injectServerPrompt("personal_context_planning", [
      { role: "user", content: prompt },
    ], profileChannelOptions(contextPlanProfileBrief));
    const planMessages = splitSystemMessages(systemPrompted);
    const response = await callRoute({
      ctx,
      round: 1,
      messages: [
        { role: "system", content: planMessages.main },
        ...(planMessages.profile ? [{ role: "system", content: planMessages.profile }] : []),
        { role: "user", content: prompt },
      ],
      routeRef: contextPlanRoute ?? route,
      logPurpose: "cloud_context_plan",
    });
    const content = response?.choices?.[0]?.message?.content ?? "";
    if (!content.trim()) throw new CloudTaskError("PLAN_OUTPUT_EMPTY", "规划生成为空输出");
    const result = {
      kind: "context_plan",
      output: content,
      completedAt: new Date().toISOString(),
      engine: "cloud-m2-context-plan",
    };
    const status = commitResult(ctx, JSON.stringify(result), {
      afterPersist: () => taskStore.updateStage(taskId, { stage: "draftReady", now: clock.now() }),
      push: { title: "个性化方案已就绪", body: "回到 Holo 查看你的专属方案", taskType: "context_plan" },
    });
    log(`规划任务完成 taskId=${taskId} chars=${content.length}`);
    return status;
  }

  /**
   * 回放摘要的后台预算钩子：主体只从任务归属解析（device_id → 服务端权益表），
   * 不依赖 HTTP 上下文、不信客户端传参。每次真实尝试独立预留与结算——
   * 此前一次预留包住了整段重试，重试的那几次等于没记账。
   */
  function digestBudgetHook(task) {
    if (!backgroundBudget) return null;
    return {
      reserve(messages, resolved) {
        const entitlement = backgroundBudget.entitlementStore?.get(task.device_id);
        const subject = backgroundSubject(task.device_id, entitlement);
        return backgroundBudget.guard.reserveDirect(subject, {
          purpose: "cloud_replay_digest",
          messages,
          maxTokens: resolved.maxTokens,
        });
      },
      settle(reservationId, usage) {
        backgroundBudget.guard.settleDirect(reservationId, usage);
      },
    };
  }

  /**
   * 回放摘要归纳（replay_digest）：单轮生成（2026-09-05 摘要云端化）。
   * - 素材 = iOS 组装的 ConsolidateRequest JSON（旧累计摘要+本期回放要点），
   *   复用快照密文列，即焚语义与深度分析完全一致
   * - 生成走 replayDigest 路由（缺省回落洞察路由再回落基础路由），与端点层 direct
   *   调用同一模板、同一模型档位
   * - 不消耗会员额度；预算走独立后台成本池，预算耗尽即失败（reason 携带错误码，
   *   客户端据此不回落直调，B03）
   * - 不打完成推送（后台静默维护，用户无感知）；完整解析以 iOS 解析器为真相源
   */
  async function runReplayDigest(ctx) {
    const { taskId, task } = ctx;
    ctx.failurePrefix = "云端摘要归纳失败";
    const material = typeof task.snapshot === "string" ? task.snapshot.trim() : "";
    if (!material) throw new CloudTaskError("DIGEST_MATERIAL_MISSING", "摘要素材缺失或为空");
    const systemPrompted = injectServerPrompt("replayDigest", [
      { role: "user", content: material },
    ]);
    const messages = [
      { role: "system", content: systemPrompted.messages[0]?.content ?? "" },
      { role: "user", content: material },
    ];
    ctx.budget = createAttemptBudget(maxTaskAttempts);
    const response = await callRoute({
      ctx,
      round: 1,
      messages,
      routeRef: digestRoute ?? insightRoute ?? route,
      logPurpose: "cloud_replay_digest",
      budgetHook: digestBudgetHook(task),
    });
    const content = response?.choices?.[0]?.message?.content ?? "";
    if (!content.trim()) throw new CloudTaskError("DIGEST_OUTPUT_EMPTY", "摘要生成为空输出");
    const result = {
      kind: "replay_digest",
      output: content,
      completedAt: new Date().toISOString(),
      engine: "cloud-digest",
    };
    const status = commitResult(ctx, JSON.stringify(result));
    log(`摘要任务完成 taskId=${taskId} chars=${content.length}`);
    return status;
  }

  /** 深度报告引擎任务（task_type=deep_report）：额度/终态/推送与旧路径同壳 */
  async function runDeepReport(ctx, snapshot) {
    const { taskId, task } = ctx;
    const writerRoute = deepReportRoutes?.writer;
    const checkerRoute = deepReportRoutes?.checker;
    // 专用路由缺失不得静默降级到别的供应商：直接受控失败
    if (!writerRoute || !checkerRoute) throw new CloudTaskError("DEEP_REPORT_ROUTES_MISSING", "深度报告模型通道未配置");
    // 两条专用路由先整体校验：任一未注册则零外发（不让 writer 先发、checker 才发现缺配置）
    resolveRoute(writerRoute, "deep_report_writer");
    resolveRoute(checkerRoute, "deep_report_checker");
    ctx.describeFailure = (error) => (error instanceof DeepReportError ? "报告生成失败，请换个问法或稍后重试" : null);
    // 目标复盘（2026-11-20 报告改版 C2）：新引擎按 goalReview 算目标事实与组件；
    // goalScope 非法 → 按普通深度报告处理（与旧引擎「降级不中断」一致），goalReview 超限 → 丢弃不用
    const deepReportGoalScopeCheck = normalizeGoalScope(snapshot.goalScope);
    const deepReportGoalScope = deepReportGoalScopeCheck.ok ? deepReportGoalScopeCheck.scope : null;
    if (snapshot.goalScope != null && !deepReportGoalScope) {
      log(`goalScope 校验失败(深度报告) taskId=${taskId} reason=${deepReportGoalScopeCheck.reason}`);
    }
    const acceptedGoalReview = deepReportGoalScope ? acceptGoalReview(snapshot.goalReview, deepReportGoalScope) : null;
    if (acceptedGoalReview) snapshot.goalReview = acceptedGoalReview;
    else delete snapshot.goalReview;
    // 与旧路径同一额度池（deepAnalysis，免费 2/天、plus 10/天），预订-提交语义一致
    reserveUserQuota(ctx, "今日深度分析额度已用完");

    // 模型调用封装：每个子阶段（档案指令化/写作/修复/核对）各用自己的专用路由，
    // 传输重试、调用日志、路由级超时统一由 callRoute 处理，不让默认路由覆盖专用模型
    const callModel = async (messages, { purpose, route, responseFormat }) => {
      const response = await callRoute({ ctx, round: 1, messages, routeRef: route, logPurpose: purpose, responseFormat });
      const content = response?.choices?.[0]?.message?.content;
      if (typeof content !== "string" || !content.trim()) {
        // 哨兵：deepReport 引擎靠 message 识别「核对员空输出」并只跳过该轮核对
        throw new CloudTaskError("EMPTY_MODEL_OUTPUT", "EMPTY_MODEL_OUTPUT");
      }
      return content;
    };
    const buildWriterMessages = (userContent) => injectPromptTypeMessages("deep_report_writer", [
      { role: "user", content: userContent },
    ], {
      // 档案由 engine 拼进用户消息（贴问题、末位，评测验证的最强位置）；
      // 这里显式关闭 system 通道，避免同一段档案出现两次
      profileBrief: undefined,
      profileChannelEnabled: false,
      profileBriefMaxBytes,
    });
    const checkerPrompt = getPrompt("deep_report_checker");
    const { result, stats } = await generateDeepReport({
      snapshot,
      question: task.question,
      callModel,
      buildWriterMessages,
      checkerSystemPrompt: checkerPrompt?.content ?? "",
      routes: deepReportRoutes,
      log,
      onStage: (stepId, status, detail = null) => {
        if (typeof taskStore.recordStageStep === "function") {
          taskStore.recordStageStep(taskId, { stepId, status, detail, now: clock.now() });
        }
      },
    });
    result.snapshotCoverage = snapshotCoverage(snapshot);
    // 目标范围原样回显（iOS 以它为报告归类的权威依据，与旧引擎一致）
    if (deepReportGoalScope) result.goalScope = deepReportGoalScope;
    note({ ...eventBase(ctx), name: "validated", stage: "cloud_deep_report" });
    const status = commitResult(ctx, JSON.stringify(result), {
      push: { title: "深度分析完成", body: "结果已就绪，点按查看", taskType: "deep_analysis" },
    });
    log(`任务完成(深度报告) taskId=${taskId} claims=${result.claims.length} 核对: 数字不符=${stats.flaggedNumbers} 语义点名=${stats.semanticProblems} 复核=${stats.secondCheckProblems} 删句=${stats.deleted.length}`);
    return status;
  }


  /** 任务类型分发：回放/摘要/规划为单轮生成（素材复用快照密文列，不走 Agent 循环）；其余为深度分析 */
  async function dispatch(ctx) {
    const { task } = ctx;
    if (task.task_type === "period_replay") return runPeriodReplay(ctx);
    if (task.task_type === "replay_digest") return runReplayDigest(ctx);
    if (task.task_type === "context_plan") return runContextPlan(ctx);
    let snapshot = null;
    try {
      snapshot = task.snapshot ? JSON.parse(task.snapshot) : null;
    } catch {
      throw new CloudTaskError("SNAPSHOT_INVALID", "快照数据损坏（JSON 解析失败）");
    }
    if (!snapshot || typeof snapshot !== "object") {
      throw new CloudTaskError("SNAPSHOT_MISSING", "快照缺失或格式非法");
    }
    // 深度报告 C 方案：事实清单 + 自由写作 + 双道核对（设计 2026-11-07）。
    // 与旧路径共享任务外壳（额度/推送/完成即焚），报告生成逻辑在 deepReport/engine.js
    if (task.task_type === "deep_report") return runDeepReport(ctx, snapshot);
    return runDeepAnalysis(ctx, snapshot);
  }

  /** 深度分析多轮循环（need_tools→工具执行→final_claims）；模型始终走基础路由 */
  async function runDeepAnalysis(ctx, snapshot) {
    const { taskId, task } = ctx;
    // 目标闭环（§6.4）：goalScope 防御性二次校验（app.js 上传时已拒绝非法值）；
    // 非法即降级为普通深度分析并留痕，不中断任务
    const goalScopeCheck = normalizeGoalScope(snapshot.goalScope);
    const goalScope = goalScopeCheck.ok ? goalScopeCheck.scope : null;
    if (snapshot.goalScope != null && !goalScope) {
      log(`goalScope 校验失败 taskId=${taskId} reason=${goalScopeCheck.reason}`);
    }
    const goalReview = goalScope ? acceptGoalReview(snapshot.goalReview, goalScope) : null;

    // 深度分析与本地 agent_loop 同池（deepAnalysis，free 2/天、plus 10/天）：
    // 预订-提交语义，失败/取消自动释放。此前云端轨道完全绕过会员额度池，
    // 免费用户本地被 2 次/天卡死而云端无限放行，属权益旁路。
    reserveUserQuota(ctx, "今日深度分析额度已用完");

    // 冻结回答任务：客户端快照顶层 answerTask（P1 起）或保守默认任务（旧客户端）。
    // 范围/类型/清单由代码声明进 system prompt，模型不得改写——「用户改写问句
    // 仍保留所选场景」与「九月只算九月」的同一真相源。
    const answerTask = normalizeAnswerTask(snapshot, task.question);
    // 时间窗解析员补位（保险二，2026-09-24）：客户端词表没冻结窗时（词表外
    // 口语表达或存量旧客户端无 answerTask），任务开始前确定性解析一次问句
    // 时间；解析出即作为主时间范围（此后 executor 护栏硬约束+taskRange 回显），
    // 解析不出保持无窗（冻结块的无窗兜底指令继续生效）。每次任务的窗口来源
    // 进日志留痕，无窗可观测。
    if (!answerTask.primaryTimeRange && answerTask.userQuestion) {
      const cutoffMs = Date.parse(snapshot?.generatedAt ?? "");
      const historyDays = Number(snapshot?.historyDays) > 0 ? Number(snapshot.historyDays) : 180;
      const snapshotStartMs = Number.isFinite(cutoffMs)
        ? cutoffMs - historyDays * 86_400_000
        : Date.now() - historyDays * 86_400_000;
      const resolvedWindow = await questionTimeResolver.resolveQuestionTime(
        answerTask.userQuestion,
        {
          nowMs: Number.isFinite(cutoffMs) ? cutoffMs : Date.now(),
          snapshotStartMs,
          snapshotEndMs: Number.isFinite(cutoffMs) ? cutoffMs : Date.now(),
          log,
          logContext: { taskId: task.id },
        }
      );
      if (resolvedWindow) {
        answerTask.primaryTimeRange = resolvedWindow;
        log(`时间窗解析 taskId=${task.id} source=resolver start=${Math.floor(resolvedWindow.startMs / 1000)} end=${Math.floor(resolvedWindow.endMs / 1000)}`);
      } else {
        log(`时间窗解析 taskId=${task.id} source=none(词表未中且问句无显式时间/解析失败)`);
      }
    } else if (answerTask.primaryTimeRange) {
      log(`时间窗解析 taskId=${task.id} source=client词表`);
    }
    const messages = [];
    const systemPrompted = injectServerPrompt("agent_loop", [
      { role: "user", content: task.question },
    ], profileChannelOptions(snapshot.profileBrief));
    const agentMessages = splitSystemMessages(systemPrompted);
    const datasetNames = Object.keys(snapshot.datasets ?? {});
    // S2 融合版：iOS 预计算确定性台账（对比指标+分期承诺+已确认事实与已知风险）
    // 注入 system 数据段——深度来自程序先算好的判断原料，模型负责判断与表达（v26）。
    const financeLedgerBlock = typeof snapshot.financeEvidenceLedger === "string" && snapshot.financeEvidenceLedger.trim()
      ? `\n<finance_evidence_ledger>\n${snapshot.financeEvidenceLedger}\n</finance_evidence_ledger>\n`
      : "";
    // 全景体检台账（2026-11-01 全景版跨域洞察）：各领域本期/上期体检指标 +
    // 按天对齐同变候选，程序算好——全景覆盖与跨域候选不再依赖模型自觉选题。
    const checkupBlock = typeof snapshot.crossDomainCheckup === "string" && snapshot.crossDomainCheckup.trim()
      ? `\n<cross_domain_checkup>\n${snapshot.crossDomainCheckup}\n</cross_domain_checkup>\n`
      : "";
    // 目标闭环（§6.4）：冻结块 + 统一事实快照；模型不得改写范围，数字以快照为准
    const goalBlock = goalScope ? buildGoalScopeBlock(goalScope, goalReview) : "";
    // 追问上云（2026-11-10 东林拍板：追问与深度分析同通道）：父报告结论摘要
    // 由 iOS 从消息库 canonical 重读后随快照上行——追问的指代（「为什么5月…」）
    // 由此可解；旧快照无此字段=行为不变。父报告数字只是背景指代，本轮结论
    // 仍须自己查工具取证，不得直接沿用父报告数字当本轮断言。
    const parentReportBlock = typeof snapshot.parentReportBrief === "string" && snapshot.parentReportBrief.trim()
      ? `\n<parent_report_context>\n${snapshot.parentReportBrief}\n</parent_report_context>\n`
      : "";
    // 口径对账开局通知：问句窗口超出数据实际覆盖时，冻结窗之后紧跟事实说明
    const snapshotTzOffset = extractSnapshotTimezoneOffsetMinutes(snapshot);
    const coverageShortfalls = windowCoverageShortfalls(snapshot, answerTask);
    const coverageNoticeBlock = windowCoverageNotice(coverageShortfalls, answerTask?.primaryTimeRange, snapshotTzOffset);
    messages.push({
      role: "system",
      content: [
        agentMessages.main,
        // 个人档案通道：紧跟主 system（任务指令），先于工具目录与冻结任务块
        agentMessages.profile,
        `${buildCloudToolCatalog(snapshot)}${financeLedgerBlock}${checkupBlock}${parentReportBlock}\n\n${buildFrozenTaskBlock(answerTask, datasetNames, task.task_type, snapshotTzOffset)}${coverageNoticeBlock}${goalBlock ? `\n\n${goalBlock}` : ""}`,
      ].filter(Boolean).join("\n\n"),
    });
    messages.push({ role: "user", content: task.question });

    // 证据池：跨轮次累积模型查得的指标与行样本，final_claims 时随结果回传设备
    // （iOS 端据此渲染「依据」与数据样例；2026-08-31 验收：此前结果只带 claims，
    // 设备端证据区块永远为空）。metric 按 metricKey 去重，rows 按数据集保留最新一次取样。
    // P0 起 metric 记录 baselineValue/comparison，validEvidenceIDs 收集本轮全部
    // canonical 引用（metricKey + 事件 ID + rows 样本 ID），交付核验按它对账。
    const metricEvidence = new Map();
    const rowsEvidence = new Map();
    const validEvidenceIDs = new Set();
    // 证据 ID → 原文摘要（AI02-A 正文数字白名单用）：claim 引用某条证据时，
    // 证据原文里出现的数字（行样本的单笔金额、派生指标值）视为可支持数字。
    const evidenceTexts = new Map();
    // 目标闭环（§6.3）：goalReview 的确定性数字先进证据池——模型引用 goal.* 指标
    // 或 goal-review:* 证据即可过交付核验，空台账定性拦截不会误杀目标回顾结论
    seedGoalReviewEvidence(goalReview, { metricEvidence, validEvidenceIDs, evidenceTexts });

    // 证据 ID → 所属数据集（必修 2/3：覆盖推导与解读闸门的证据归属）
    const evidenceDatasets = new Map();
    function collectEvidence(toolRequests, toolResults) {
      toolResults.forEach((result, index) => {
        if (result.status !== "success") return;
        for (const metric of result.metrics ?? []) {
          if (!metric?.metricKey) continue;
          // 复合键防中文分组撞名：餐饮/交通等 sanitize 后同为 "__"，按裸 metricKey
          // 去重会把除首组外的分组证据全丢（生产分类多为中文，实锤命中）。
          const poolKey = `${metric.metricKey}|${metric.comparison ?? "all"}`;
          if (metricEvidence.has(poolKey)) continue;
          metricEvidence.set(poolKey, {
            kind: "metric",
            metricKey: metric.metricKey,
            dataset: metric.dataset ?? null,
            group: metric.comparison ?? null,
            value: metric.value,
            unit: metric.unit ?? null,
            baselineValue: metric.baselineValue ?? null,
            formula: metric.formula ?? null,
            sourceCount: Array.isArray(metric.sourceRecordIDs) ? metric.sourceRecordIDs.length : 0,
          });
          validEvidenceIDs.add(metric.metricKey);
          validEvidenceIDs.add(`dynamic-${metric.metricKey}`);
        }
        for (const event of result.events ?? []) {
          if (typeof event?.id === "string" && event.id) {
            validEvidenceIDs.add(event.id);
            if (typeof event.excerpt === "string" && event.excerpt) {
              evidenceTexts.set(event.id, event.excerpt);
            }
          }
        }
        const request = toolRequests[index];
        if (request?.tool === "snapshot_rows" && Array.isArray(result.events)) {
          const dataset = request.parameters?.source ?? null;
          const excerpts = result.events.map((event) => event.excerpt).filter(Boolean);
          for (const event of result.events) {
            if (typeof event?.id === "string" && event.id && dataset) {
              evidenceDatasets.set(event.id, dataset);
            }
          }
          if (excerpts.length > 0) {
            rowsEvidence.set(dataset ?? "_", { kind: "rows", dataset, count: excerpts.length, excerpts });
          }
        }
      });
    }

    function evidenceSnapshot() {
      const metrics = [...metricEvidence.values()].slice(-16);
      const rows = [...rowsEvidence.values()].slice(-4);
      return [...metrics, ...rows];
    }

    // 交付核验只给一次修复轮：第一次 final_claims 不过核验时把具体问题喂回
    // 模型重发；第二次仍空 claims 则诚实失败（不包装成普通完成）。
    let deliveryRepairUsed = false;
    const recordLoopStep = (stepId, status, detail = null) => {
      if (typeof taskStore.recordStageStep === "function") {
        taskStore.recordStageStep(taskId, { stepId, status, detail });
      }
    };
    const loopHasProfile = Boolean(typeof snapshot.profileBrief === "string" && snapshot.profileBrief.trim());
    const loopConfirmedCount = typeof snapshot.confirmedKnowledgeBrief === "string"
      ? snapshot.confirmedKnowledgeBrief.split("\n").map((l) => l.trim()).filter(Boolean).length
      : 0;
    recordLoopStep(
      "read_memory",
      "done",
      loopHasProfile && loopConfirmedCount > 0
        ? `参考了个人档案及 ${loopConfirmedCount} 条已确认理解`
        : loopHasProfile
          ? "已加载个人档案"
          : loopConfirmedCount > 0
            ? `参考了 ${loopConfirmedCount} 条已确认理解`
            : "未填写个人档案，仅基于现有记录分析",
    );
    recordLoopStep("compute_facts", "running", "正在检索与统计相关记录");

    for (let round = 1; round <= maxRounds; round += 1) {
      // 取消检查点：每轮调用模型前查一次资格（取消/过期后不再白烧剩余轮次，额度由统一收尾释放）
      ensureLive(taskId, ctx.signal, ctx.generation);
      if (round > 1) {
        recordLoopStep("deep_analysis", "running", `正在进行第 ${round} 轮交叉分析`);
      }
      const response = await callRoute({ ctx, round, messages, routeRef: route, logPurpose: "cloud_deep_analysis" });
      const content = response?.choices?.[0]?.message?.content ?? "";
      const validation = validateAgentLoopContent(content);
      if (!validation.valid) {
        // 契约故障按一轮消耗处理后继续（与网关侧同策略：不提前终止任务）。
        // 观察性：记形状类别与内容长度即可分辨截断/空输出；校验错误文案与内容
        // 片段都可能带出模型输出（JSON 解析错误会回显原文），不进诊断日志。
        const validationError = String(validation.error ?? "");
        const safeReason = validationError.startsWith("Invalid JSON:") ? "invalid_json" : (validationError || "unknown");
        log(`轮次 ${round}/${maxRounds} taskId=${taskId} status=invalid_json（已请求重发） reason=${safeReason} contentLength=${content.length}`);
        messages.push({ role: "assistant", content });
        messages.push({
          role: "user",
          content: `上一轮输出未通过协议校验，请丢弃坏结构并重新输出完整 JSON（status 只能是 need_tools/need_more_analysis/final_claims）。具体错误：${validation.error ?? "未知"}。按错误位置修正字段形状，不要原样重发。`,
        });
        continue;
      }
      let output;
      try {
        output = JSON.parse(validation.content);
      } catch {
        throw new CloudTaskError("MODEL_OUTPUT_PARSE_FAILED", "模型输出解析失败");
      }
      messages.push({ role: "assistant", content: validation.content });

      const requestedTools = (Array.isArray(output.toolRequests) ? output.toolRequests : [])
        .map((r) => `${r.tool}${r.query ? `:${r.query}` : ""}${(r.dynamicPlan ?? r.parameters?.dynamicPlan)?.source ? `(${(r.dynamicPlan ?? r.parameters?.dynamicPlan).source})` : ""}`)
        .join(",");
      log(`轮次 ${round}/${maxRounds} taskId=${taskId} status=${output.status} claims=${(output.claims ?? []).length}${requestedTools ? ` tools=${requestedTools}` : ""}`);

      if (output.status === "final_claims") {
        recordLoopStep("compute_facts", "done");
        recordLoopStep("deep_analysis", "done");
        recordLoopStep("verify_facts", "running", "正在核对结论与证据数字");
        // 交付核验（§3.4）：空 claims 不允许完成；数字断言/引用对不上 Ledger 的
        // 降级剥离并记 warning；叙事字段编数清空。「JSON 合法」不等于「可交付」。
        const financeLedgerNumbers = financeLedgerBlock
          ? extractCheckableNumbers(financeLedgerBlock).filter((n) => n >= 100)
          : [];
        // 全景体检台账数字进白名单（不过滤量级：117 支/147% 这类小数字结论
        // 全靠它过核验；日期噪声 10-31 一并放行，属可接受放宽）
        const checkupNumbers = checkupBlock ? extractCheckableNumbers(checkupBlock) : [];
        // 目标闭环：goalReview 冻结块里的确定性数字并入白名单（4800/3300 等直接可引用）
        const goalNumbers = goalBlock ? extractCheckableNumbers(goalBlock) : [];
        const verified = verifyDelivery(output, {
          metricLedger: metricEvidence,
          validEvidenceIDs,
          evidenceTexts,
          financeLedgerNumbers: [...financeLedgerNumbers, ...checkupNumbers, ...goalNumbers],
          evidenceDatasets,
        });
        // 必修 2：全景覆盖闸门——活跃领域（冻结窗内有行）必须被 claims 覆盖。
        // 缺覆盖进修复轮点名补齐；修复后仍缺则如实带 warning 交付（客户端标注）。
        const missingDomains = checkupBlock
          ? [...activePanoramaDomains(snapshot, answerTask)]
            .filter((domain) => !coveredPanoramaDomains(verified.claims, metricEvidence, evidenceDatasets).has(domain))
          : [];
        // 修复轮触发（2026-10-04 体检 AI02 扩展）：空 claims 或有 claim 被核验
        // 撤回（数字不一致/空台账定性规律）或全景缺域，都给一次重发机会，原因喂回模型；
        // 第二次仍不过则只交付幸存 claims（全撤光走下方诚实失败）。
        if ((verified.emptyClaims || verified.droppedClaims.length > 0 || missingDomains.length > 0) && !deliveryRepairUsed) {
          deliveryRepairUsed = true;
          const baseDetail = verified.droppedClaims.length > 0
            ? `final_claims 未通过交付核验，以下结论被撤回：\n${verified.droppedClaims.map((d) => `· ${d.excerpt ? `${d.excerpt} ` : ""}（${d.reason}）`).join("\n")}\n请重新输出完整 final_claims：金额/数量等数字必须与工具查得结果一致，对不上就去掉具体数字；断言值与正文数字必须从 toolResults 或证据摘要逐字复制（含派生指标的值），禁止自己换算百分比或重算合计；比例/系数/差值类派生数字不能凭空给——要么用 dynamicPlan 的 derivations（ratio/rate/percentageChange）让系统把它算成可核验指标，要么在同一条正文里同时写出算出它的两个工具查得底数（如「食品支出 28584 元 / 总支出 166236 元，占比约 17.2%」）；没有任何数据支持时不得输出「主要/最多/持续上升」这类定性规律，改为说明缺少什么数据、哪部分不能判断。`
            : "final_claims 不允许为空：请基于已查到的证据输出至少一条 claim 直接回答用户问题；关键证据不存在时，输出一条说明「缺什么数据、因此哪部分不能判断」的 observation claim，而不是空数组。";
          const repairDetail = missingDomains.length > 0
            ? `${baseDetail}\n全景体检必须逐域覆盖：以下领域在时间窗内有数据但报告未覆盖——${missingDomains.join("、")}。请为每个缺失领域补一条 claim，并在 claim 上带 "domain" 字段（finance/health/habit/task/thought/goal 之一）。`
            : baseDetail;
          log(`轮次 ${round}/${maxRounds} taskId=${taskId} 交付核验不过（empty=${verified.emptyClaims} dropped=${verified.droppedClaims.length} missingDomains=${missingDomains.join(",") || "-"}），请求重发`);
          messages.push({ role: "assistant", content: validation.content });
          messages.push({
            role: "user",
            content: repairDetail,
          });
          continue;
        }
          if (verified.emptyClaims) {
            throw new CloudTaskError("NO_VERIFIABLE_CLAIMS", "模型未能产出可核验的结论（无 claim），请换个问法或稍后重试");
          }
          note({ ...eventBase(ctx), name: "validated", stage: "cloud_deep_analysis" });
        // 目标闭环（§6.5）：修正草案白名单消毒；身份字段由服务端生成，引用必须落在快照集合内
        const sanitizedDraft = goalScope
          ? sanitizeGoalAdjustmentDraft(output.goalAdjustmentDraft, goalScope, goalReview)
          : { draft: null, warnings: [] };
        const result = {
          title: verified.title,
          // v17/v21 叙事字段（温暖陪伴 P0 契约止损）：Validator 已规范化门控，
          // 此前落库丢弃导致设备端只能拼「发现 N/分号」——温度在这层丢失。
          // 交付核验只清空与 Ledger 冲突的编数字段，不另造叙事。
          narrativeSummary: verified.narrativeSummary,
          keyInsight: verified.keyInsight,
          reportStructure: verified.verifiedReportStructure ?? null,
          claims: verified.claims,
          reasoning: output.reasoning ?? "",
          evidence: evidenceSnapshot(),
          warnings: [
            ...verified.warnings,
            ...sanitizedDraft.warnings,
            // 必修 2：修复后仍缺域 → 如实标注（客户端范围行提示），不静默
            ...(missingDomains.length > 0 ? [`DOMAIN_COVERAGE_MISSING:${missingDomains.join(",")}`] : []),
          ],
          // 目标闭环（§6.4）：范围原样回显，客户端据此归类「目标」并双入口同报告；
          // 修正草案经消毒后随结果下发（无合法操作时为 null，报告仍可读）
          goalScope: goalScope ?? null,
          goalAdjustmentDraft: sanitizedDraft.draft,
          // S03（2026-10-04 体检）：快照覆盖完整性回显——截断发生时客户端
          // 在报告范围行如实标注，截断明细不再冒充全量
          snapshotCoverage: snapshotCoverage(snapshot, answerTask),
          snapshotCutoffAt: answerTask.snapshotCutoffAt,
          taskRange: answerTask.primaryTimeRange
            ? {
              label: answerTask.primaryTimeRange.label,
              start: Math.floor(answerTask.primaryTimeRange.startMs / 1000),
              end: Math.floor(answerTask.primaryTimeRange.endMs / 1000),
            }
            : null,
          completedAt: new Date().toISOString(),
          engine: "cloud-m2a",
        };
        recordLoopStep("verify_facts", "done", "事实与数字核验完成");
        recordLoopStep("finalize_report", "running");
        const status = commitResult(ctx, JSON.stringify(result), {
          push: { title: "深度分析完成", body: "结果已就绪，点按查看", taskType: "deep_analysis" },
        });
        log(`任务完成 taskId=${taskId} rounds=${round} claims=${result.claims.length} evidence=${result.evidence.length}${verified.warnings.length ? ` warnings=${verified.warnings.join(",")}` : ""}`);
        return "completed";
      }

      const toolRequests = Array.isArray(output.toolRequests) ? output.toolRequests : [];
      if (toolRequests.length > 0) {
        const toolResults = executeToolRequests(toolRequests, snapshot, { taskId, round }, answerTask.primaryTimeRange);
        collectEvidence(toolRequests, toolResults);
        const failures = toolResults
          .filter((r) => r.status === "error")
          .map((r) => `${r.tool}:${r.error?.code}`);
        if (failures.length > 0) {
          log(`工具失败 taskId=${taskId} round=${round}: ${failures.join(" | ").slice(0, 400)}`);
        }
        messages.push({
          role: "user",
          content: `toolResults: ${JSON.stringify(toolResults)}`,
        });
      } else {
        messages.push({
          role: "user",
          content: "继续（need_more_analysis 已收到，请基于现有证据推进或给出 final_claims）。",
        });
      }
    }

    // 轮次耗尽仍未形成最终结论：诚实失败，不包装成完成
    throw new CloudTaskError("MAX_ROUNDS_EXCEEDED", `超过最大轮次（${maxRounds}）未能形成最终结论`);
  }

  /**
   * 额度模式（D1）：优先级 任务行持久化的模式 → 台账证据 → 进程默认值。
   * 历史行没有持久化模式时先查台账：有本任务的已提交记录说明它已经扣过——不得再扣
   * 第二次，返回 null 交由调用方受控暂停；只有预留记录则沿用当时的池；都没有才用默认值
   * （此时从未扣过费，按当前规则取池是安全的）。
   */
  function resolveQuotaMode(task, row) {
    if (row.quota_mode === "legacy" || row.quota_mode === "credits") return row.quota_mode;
    if (!quotaLedger || typeof quotaLedger.findByAction !== "function") return defaultQuotaMode;
    const { quotaType, actionId } = quotaIdentityFor(task.task_type, task.id);
    const evidence = quotaLedger.findByAction({ actionId, quotaType });
    if (evidence.some((item) => item.status === "committed")) return null;
    const reserved = evidence.find((item) => item.status === "reserved");
    if (reserved) return reserved.quota_type === QUOTA_TYPES.credits ? "credits" : "legacy";
    log(`额度模式按默认值 taskId=${task.id} mode=${defaultQuotaMode}`);
    return defaultQuotaMode;
  }

  /**
   * 调度器领取成功后的执行入口：不再领取，直接跑任务并返回最终状态。
   * 所有异常在内部落终态不上抛（fire-and-forget 调用安全）。
   */
  async function executeClaimed({ taskId, row, generation, signal }) {
    const task = taskStore.getDecrypted(taskId, ["question", "snapshot"]);
    if (!task) return "missing";
    const quotaMode = resolveQuotaMode(task, row);
    const ctx = {
      taskId,
      task,
      generation,
      deviceId: task.device_id,
      quotaMode,
      signal,
      reservation: null,
      billing: "none", // none | reserved | committed | re_settled | unsettled | released
      budget: null,
      // 业务事件（C1）的计数底数：真实上游请求数、累计用量、本次执行起点
      upstreamAttempts: 0,
      promptTokens: 0,
      completionTokens: 0,
      startedAt: clock.now(),
      failurePrefix: "云端执行失败",
      describeFailure: null,
      onFailure: null,
    };
    if (quotaMode == null) {
      // 额度状态对不上（任务未完成却已有扣费记录）：不执行、不扣费，受控暂停
      return finalizeFailure(ctx, new CloudTaskError("QUOTA_STATE_REVIEW", "此任务的额度状态需要核对，暂未执行"));
    }
    try {
      return await dispatch(ctx);
    } catch (error) {
      return finalizeFailure(ctx, error);
    }
  }

  const scheduler = createCloudTaskScheduler({
    store: taskStore,
    execute: executeClaimed,
    clock,
    timers: clock.timers, // 与注入时钟配套的定时器（测试里手动触发续租与唤醒）
    limits: scheduling,
    emit: note,
    log,
  });

  /**
   * 唤起一个任务（唯一入口）。上传触发、启动扫描、重试到期都走这里，由调度器决定何时执行：
   * 有名额就立即领取执行并返回最终状态；同一任务已在执行则如实返回 running；
   * 等名额的唤起在任务落定后返回其最终状态。
   * quotaMode 由上传路径按当时规则解析后传入并随任务持久化；不传（启动恢复）则沿用
   * 任务行上持久化的模式，不随进程默认值漂移。
   */
  function run(taskId, { quotaMode = null } = {}) {
    return scheduler.submit(taskId, { quotaMode });
  }

  /** 启动恢复：只重排租约已过期的任务，然后开始持续领取（含启动扫描没列到的后续任务） */
  function resume() {
    return scheduler.resume();
  }

  /** 关停：停止领取 → 等在途任务结束 → 超时则中止并交还队列 */
  function shutdown(options) {
    return scheduler.drain(options);
  }

  return { run, resume, shutdown, stats: () => scheduler.stats(), quiesce: () => scheduler.quiesce() };
}
