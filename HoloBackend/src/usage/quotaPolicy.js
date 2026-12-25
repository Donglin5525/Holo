export const QUOTA_TYPES = Object.freeze({
  credits: "credits",
  chat: "chat",
  deepAnalysis: "deepAnalysis",
  naturalLanguageFinance: "naturalLanguageFinance",
  naturalLanguageTask: "naturalLanguageTask",
  asr: "asr",
  vision: "vision",
  memoryInsight: "memoryInsight",
  lifePlan: "lifePlan",
  taskSplit: "taskSplit",
  receiptBooking: "receiptBooking",
});

// 老版本客户端（<=1.2.1）的独立限次池口径：仅 8 个既有 key，不含 credits 与 vision。
export const LEGACY_QUOTA_TYPES = Object.freeze([
  QUOTA_TYPES.chat,
  QUOTA_TYPES.deepAnalysis,
  QUOTA_TYPES.naturalLanguageFinance,
  QUOTA_TYPES.naturalLanguageTask,
  QUOTA_TYPES.asr,
  QUOTA_TYPES.memoryInsight,
  QUOTA_TYPES.lifePlan,
  QUOTA_TYPES.taskSplit,
]);

export const LEGACY_QUOTA_POLICY = Object.freeze({
  free: Object.freeze({
    [QUOTA_TYPES.chat]: Object.freeze({ limit: 15, period: "day" }),
    [QUOTA_TYPES.deepAnalysis]: Object.freeze({ limit: 1, period: "day" }),
    [QUOTA_TYPES.naturalLanguageFinance]: Object.freeze({ limit: 20, period: "day" }),
    [QUOTA_TYPES.naturalLanguageTask]: Object.freeze({ limit: 20, period: "day" }),
    [QUOTA_TYPES.asr]: Object.freeze({ limit: 20, period: "day", maxSeconds: 60 }),
    [QUOTA_TYPES.memoryInsight]: Object.freeze({ limit: 1, period: "week" }),
    [QUOTA_TYPES.lifePlan]: Object.freeze({ limit: 1, period: "week" }),
    [QUOTA_TYPES.taskSplit]: Object.freeze({ limit: 5, period: "month" }),
  }),
  plus: Object.freeze({
    [QUOTA_TYPES.chat]: Object.freeze({ limit: 30, period: "day" }),
    [QUOTA_TYPES.deepAnalysis]: Object.freeze({ limit: 10, period: "day" }),
    [QUOTA_TYPES.naturalLanguageFinance]: Object.freeze({ limit: 50, period: "day" }),
    [QUOTA_TYPES.naturalLanguageTask]: Object.freeze({ limit: 50, period: "day" }),
    [QUOTA_TYPES.asr]: Object.freeze({ limit: 50, period: "day", maxSeconds: 300 }),
    [QUOTA_TYPES.memoryInsight]: Object.freeze({ limit: 1, period: "day" }),
    [QUOTA_TYPES.lifePlan]: Object.freeze({ limit: 2, period: "week" }),
    [QUOTA_TYPES.taskSplit]: Object.freeze({ limit: 100, period: "month" }),
  }),
});

export const CREDIT_POOL_LIMITS = Object.freeze({
  free: Object.freeze({ limit: 60, period: "month" }),
  plus: Object.freeze({ limit: 1000, period: "month" }),
});

// 积分规则 v2（2026-12-22《Holo积分与触顶体验产品方案》）。服务端按稳定主体逐个开启；
// 未开启的主体沿用上面的 v1 上限与「余额不够全价就拒绝」。
// - 免费月额度提到 100，不累积；首次用完月额度赠一笔体验积分，30×24 小时有效、一生一次
// - 受理时余额为正就做完这一次：实扣不超过受理时的可用余额，差额由 Holo 承担
export const CREDIT_RULES_V2 = Object.freeze({
  rulesVersion: 2,
  freeLimit: 100,
  firstCapGrant: Object.freeze({ kind: "first_cap", amount: 60, ttlMs: 30 * 24 * 60 * 60 * 1000 }),
});

export const ASR_MAX_SECONDS = Object.freeze({
  free: 60,
  plus: 300,
});

// 统一月度积分池权重（仅服务端计费，不对外暴露价目表）：
// - 一句话记账 / 待办：1 分/次
// - 对话 / 任务拆解 / 每周计划 / 记忆刷新：2 分/次
// - 截图识别：3 分/次；语音转写：3 分/分钟（向上取整）
// - 截图记账（进入记账流程的一次操作，含明细、重试、复核）：2 分/次
// - 深度洞察：40 分/次
export const CREDIT_COST_BY_ACTION = Object.freeze({
  [QUOTA_TYPES.naturalLanguageFinance]: 1,
  [QUOTA_TYPES.naturalLanguageTask]: 1,
  [QUOTA_TYPES.chat]: 2,
  [QUOTA_TYPES.taskSplit]: 2,
  [QUOTA_TYPES.lifePlan]: 2,
  [QUOTA_TYPES.memoryInsight]: 2,
  [QUOTA_TYPES.vision]: 3,
  [QUOTA_TYPES.receiptBooking]: 2,
  [QUOTA_TYPES.asr]: 3,
  [QUOTA_TYPES.deepAnalysis]: 40,
});

export const QUOTA_POLICY = Object.freeze({
  free: buildTierPolicy("free"),
  plus: buildTierPolicy("plus"),
});

function buildTierPolicy(tier) {
  const pool = CREDIT_POOL_LIMITS[tier];
  const entries = Object.values(QUOTA_TYPES).map((quotaType) => {
    if (quotaType === QUOTA_TYPES.credits) {
      return [quotaType, { limit: pool.limit, period: pool.period, cost: 1, maxSeconds: null }];
    }
    const cost = CREDIT_COST_BY_ACTION[quotaType] ?? 1;
    const rule = {
      limit: Math.floor(pool.limit / cost),
      period: pool.period,
      cost,
    };
    if (quotaType === QUOTA_TYPES.asr) {
      rule.maxSeconds = ASR_MAX_SECONDS[tier];
    }
    return [quotaType, Object.freeze(rule)];
  });
  return Object.freeze(Object.fromEntries(entries));
}

const DAY_FORMATTER = new Intl.DateTimeFormat("en-CA", {
  timeZone: "Asia/Shanghai",
  year: "numeric",
  month: "2-digit",
  day: "2-digit",
});

export function getCreditPoolRule(tier) {
  const normalizedTier = tier === "plus" ? "plus" : "free";
  return CREDIT_POOL_LIMITS[normalizedTier];
}

export function creditCostForAction(quotaType, { durationSeconds = null } = {}) {
  if (quotaType === QUOTA_TYPES.credits) return 1;
  if (!(quotaType in CREDIT_COST_BY_ACTION)) {
    throw new Error(`Unknown quota type: ${quotaType}`);
  }
  const baseCost = CREDIT_COST_BY_ACTION[quotaType];
  if (quotaType === QUOTA_TYPES.asr) {
    const minutes = Number.isFinite(durationSeconds) && durationSeconds > 0
      ? Math.max(1, Math.ceil(durationSeconds / 60))
      : 1;
    return minutes * baseCost;
  }
  return baseCost;
}

export function getQuotaRule(tier, quotaType) {
  const normalizedTier = tier === "plus" ? "plus" : "free";
  const rule = QUOTA_POLICY[normalizedTier]?.[quotaType];
  if (!rule) throw new Error(`Unknown quota type: ${quotaType}`);
  return rule;
}

export function getLegacyQuotaRule(tier, quotaType) {
  const normalizedTier = tier === "plus" ? "plus" : "free";
  const rule = LEGACY_QUOTA_POLICY[normalizedTier]?.[quotaType];
  if (!rule) throw new Error(`Unknown legacy quota type: ${quotaType}`);
  return rule;
}

export function quotaPeriodForDate(date, period) {
  const day = shanghaiDateString(date);
  if (period === "day") {
    return { periodKey: `day:${day}`, resetAt: `${addDays(day, 1)}T00:00:00+08:00` };
  }
  if (period === "week") {
    const start = startOfShanghaiWeek(day);
    return { periodKey: `week:${start}`, resetAt: `${addDays(start, 7)}T00:00:00+08:00` };
  }
  if (period === "month") {
    const month = day.slice(0, 7);
    return { periodKey: `month:${month}`, resetAt: `${nextMonthStart(month)}T00:00:00+08:00` };
  }
  throw new Error(`Unknown quota period: ${period}`);
}

export function shanghaiDateString(date) {
  return DAY_FORMATTER.format(date);
}

function addDays(dayString, count) {
  const [year, month, day] = dayString.split("-").map(Number);
  return new Date(Date.UTC(year, month - 1, day + count)).toISOString().slice(0, 10);
}

function startOfShanghaiWeek(dayString) {
  const [year, month, day] = dayString.split("-").map(Number);
  const utc = new Date(Date.UTC(year, month - 1, day));
  const weekday = utc.getUTCDay() || 7;
  return new Date(Date.UTC(year, month - 1, day - weekday + 1)).toISOString().slice(0, 10);
}

function nextMonthStart(monthString) {
  const [year, month] = monthString.split("-").map(Number);
  const nextYear = month === 12 ? year + 1 : year;
  const nextMonth = month === 12 ? 1 : month + 1;
  return `${String(nextYear).padStart(4, "0")}-${String(nextMonth).padStart(2, "0")}-01`;
}
