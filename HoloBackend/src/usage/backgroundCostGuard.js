import { AsyncLocalStorage } from "node:async_hooks";
import { createHash, randomUUID } from "node:crypto";
import { GatewayError } from "../errors.js";

// 仅后台维护共用此预算；主动聊天、分析、语音不占用。
// replayDigest（2026-10-20 报告理解方案修订1）：回放摘要直调轨道的真实 purpose，
// 进集合并经 chat/completions 入口守卫建域；云端轨道 worker 走 reserveDirect。
// discovery_candidate_v1 / discovery_verify_v1（2026-10-23「一个发现」G3）：
// 专用控制器阶段调用，走正常 provider wrap（不 reserveDirect），
// 阶段路径由 backgroundPathPurpose 前缀匹配建域，成本并入后台总预算。
export const BACKGROUND_PURPOSES = new Set([
  "personal_context_extraction", "personal_context_verification",
  "understanding_proposal", "portrait_synthesis",
  "memory_observer", "memory_domain_extraction", "memory_cross_domain_fusion",
  "thought_organization", "thought_tag_convergence",
  "thought_organize_a", "thought_organize_r", "thought_organize_b",
  "thought_semantic_relate_v1", "thought_category_brief_v1",
  "thought_topic_name_v1", "thought_topic_summary_v1",
  // 想法脉络核对（2026-11-16 想法方案 §5 B1/§6 C2）：供应商调用经 wrapProviders
  // 记入后台总预算；路由内自建入口闸后显式 run(subject) 建域（见 app.js verify-followup）。
  "thought_followup_v1",
  "replayDigest",
  "discovery_candidate_v1", "discovery_verify_v1",
  // v3 选题（2026-11-08）：一次调用级厘级成本，与旧发现两阶段共发现池。
  "discovery_topic_v1",
  // v4 洞察化（2026-11-20）：每天一条的洞察生成，后台成本桶（与画像合成同口径）。
  "discovery_insight_v2",
  // 新版「今天」每日编排（2026-12-06 共用理解底座 Phase 2）：每日首开 1 次后台轻量编排。
  "today_daily_brief",
]);

export const BACKGROUND_PATHS = {
  "/v1/thoughts/organize": "thought_organize_a",
  "/v1/thoughts/semantic-relate": "thought_semantic_relate_v1",
  "/v1/thoughts/category-brief": "thought_category_brief_v1",
  "/v1/thoughts/topic-name": "thought_topic_name_v1",
  "/v1/thoughts/topic-summary": "thought_topic_summary_v1",
};

// 「一个发现」两阶段路径（含动态 runID 段，无法静态枚举，前缀匹配）
const BACKGROUND_PATH_PREFIXES = [
  { prefix: "/v1/discovery/runs/", suffix: "/candidates", purpose: "discovery_candidate_v1" },
  // 1.1.5 S3：异步启动同样是候选模型调用，入口闸（字节/最低版本/预算试探）一致生效；
  // 取件端点 /candidates/result 不调用模型，不归入后台 purpose
  { prefix: "/v1/discovery/runs/", suffix: "/candidates/async", purpose: "discovery_candidate_v1" },
  { prefix: "/v1/discovery/runs/", suffix: "/verify", purpose: "discovery_verify_v1" },
  // v3 选题端点（静态路径，2026-11-08）
  { prefix: "/v1/discovery/topic", suffix: "/topic", purpose: "discovery_topic_v1" },
];

/** 入口守卫的路径→purpose 解析：静态表精确匹配 + 发现阶段路径前缀匹配。 */
export function backgroundPathPurpose(path) {
  const exact = BACKGROUND_PATHS[path];
  if (exact) return exact;
  for (const { prefix, suffix, purpose } of BACKGROUND_PATH_PREFIXES) {
    if (path.startsWith(prefix) && path.endsWith(suffix)) return purpose;
  }
  return null;
}

const hash = (value) => createHash("sha256").update(value).digest("hex");
// 同证据「正在处理」的判定窗口：覆盖服务端 deadline（默认 30 秒）并留余量；
// 超过它的占位视为进程崩溃残留，按 retry_at 进入冷却（与拆分前的行为一致）。
const BRIEF_INFLIGHT_WINDOW_MS = 90 * 1000;
const micro = (cny) => Math.ceil(cny * 1_000_000);
const validTokens = (value) => Number.isSafeInteger(value) && value >= 0;

/** 发现专用池的 purpose 集合（subject 级限额按此拆池；global 级不受影响）。 */
const DISCOVERY_POOL_PURPOSES = new Set(["discovery_candidate_v1", "discovery_verify_v1", "discovery_topic_v1"]);

export function backgroundSubject(deviceId, entitlement) {
  // 只采用服务端已验证的原始交易号；验收模式切换不重置预算。
  return hash(entitlement?.originalTransactionId
    ? `purchase:${entitlement.environment}:${entitlement.originalTransactionId}`
    : `device:${deviceId}`);
}

/**
 * 开发设备池判定（2026-11-09）：上报过 build_channel=debug 产品埋点的设备视为开发设备。
 * 同时登记设备主体与已验证购买主体（开发机若有沙盒订阅，主体按交易号计）。
 * 每 10 分钟刷新；新装模拟器在首条埋点到达前按真实用户池记账（保守方向）。
 * 埋点由客户端上报、可被伪造——伪造者只能挤占开发池，开发全局闸封顶，真实用户池不受影响。
 */
export function createDevSubjectResolver({ db, entitlementStore, now = Date.now, ttlMs = 10 * 60_000 }) {
  const debugDevices = db.prepare("SELECT DISTINCT device_id FROM product_events WHERE build_channel = 'debug'");
  let subjects = new Set();
  let loadedAt = -Infinity;
  return (subject) => {
    if (now() - loadedAt >= ttlMs) {
      subjects = new Set(debugDevices.all().flatMap(({ device_id: deviceId }) => [
        backgroundSubject(deviceId),
        backgroundSubject(deviceId, entitlementStore.get(deviceId)),
      ]));
      loadedAt = now();
    }
    return subjects.has(subject);
  };
}

function periods(now) {
  const local = new Date(now + 8 * 3600_000).toISOString();
  const day = local.slice(0, 10);
  const month = local.slice(0, 7);
  const resetDay = Date.parse(`${day}T00:00:00+08:00`) + 86400_000;
  const [year, mon] = month.split("-").map(Number);
  const resetMonth = Date.UTC(year, mon, 1) - 8 * 3600_000;
  return { day, month, resetDay, resetMonth };
}

export function createBackgroundCostGuard(db, config, now = Date.now, { isDevSubject } = {}) {
  for (const key of ["dailyCNY", "monthlyCNY", "discoveryDailyCNY", "discoveryMonthlyCNY",
    "globalDailyCNY", "globalMonthlyCNY",
    "inputPerMillionCNY", "outputPerMillionCNY", "cachedPerMillionCNY", "maxInputBytes", "minBuild"]) {
    if (!Number.isFinite(config[key]) || config[key] <= 0) {
      throw new Error(`Invalid background cost guard setting: ${key}`);
    }
  }
  // 开发设备池：注入判定函数且未被 env 关闭时启用；否则全部按真实用户池（prod）记账，行为与拆池前一致。
  const devPoolEnabled = Boolean(isDevSubject) && config.devPoolEnabled !== false;
  if (devPoolEnabled) {
    for (const key of ["dailyCNY", "monthlyCNY", "discoveryDailyCNY", "discoveryMonthlyCNY", "globalDailyCNY", "globalMonthlyCNY"]) {
      if (!Number.isFinite(config.dev?.[key]) || config.dev[key] <= 0) {
        throw new Error(`Invalid background cost guard setting: dev.${key}`);
      }
    }
  }
  db.exec(`
    CREATE TABLE IF NOT EXISTS background_cost_calls (
      id TEXT PRIMARY KEY, subject TEXT NOT NULL, day TEXT NOT NULL, month TEXT NOT NULL,
      purpose TEXT NOT NULL, reserved_micro INTEGER NOT NULL, charged_micro INTEGER,
      created_at INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS background_cost_day ON background_cost_calls(day, subject);
    CREATE INDEX IF NOT EXISTS background_cost_month ON background_cost_calls(month, subject);
    CREATE TABLE IF NOT EXISTS background_brief_attempts (
      fingerprint TEXT PRIMARY KEY, retry_at INTEGER NOT NULL
    );
  `);
  // 2026-11-09 开发设备池：账本按池记账（prod=真实用户，dev=开发设备）；拆池前的旧行默认 prod。
  const ledgerColumns = new Set(db.prepare("PRAGMA table_info(background_cost_calls)").all().map((column) => column.name));
  if (!ledgerColumns.has("pool")) {
    db.exec("ALTER TABLE background_cost_calls ADD COLUMN pool TEXT NOT NULL DEFAULT 'prod'");
  }
  // 2026-12-19 B2：冷却表补 acquired_at（占位时刻），用来区分「同证据正在处理」与「失败后冷却」。
  // 此前两种状态都表达成 retry_at = now + 24h，并发到达的第二个请求会被误报为 24 小时冷却；
  // 客户端一旦按 resetAt 退避，就会把一个马上能完成的任务推迟一整天。自建表就地升级，不动 db/migrations.js。
  const attemptColumns = new Set(db.prepare("PRAGMA table_info(background_brief_attempts)").all().map((column) => column.name));
  if (!attemptColumns.has("acquired_at")) {
    db.exec("ALTER TABLE background_brief_attempts ADD COLUMN acquired_at INTEGER");
  }
  // 只保留核账所需的近 90 天元数据；当前月预算与在途预留不会被清理。
  db.prepare("DELETE FROM background_cost_calls WHERE created_at < ?").run(now() - 90 * 86400_000);
  db.prepare("DELETE FROM background_brief_attempts WHERE retry_at <= ?").run(now());
  const scope = new AsyncLocalStorage();
  // 2026-10-30 拆池：发现两 purpose 与后台整理分池止损——后台池被想法整理类任务烧穿时
  // 连坐饿死「一个发现」的首次体验（10-28 东林真机事故：月池 ¥2 已耗 ¥200，首跑
  // candidate 必 429）。subject 级日/月限额按池独立；global 级仍聚合全部调用兜底。
  // discoveryOnly 参数：1=只聚合发现池，0=只聚合后台池，-1=全部（global 检查用）。
  // global 检查只聚合同一账本池（@pool）：开发设备流量不占真实用户的全局止损闸，反之亦然。
  // 开发池关闭（env 回退）时 @pool 传 NULL＝聚合全部账本池：当月已记入 dev 池的花费重新计入总闸，与拆池前严格一致。
  // subject 级不分账本池：一个主体的历史花费始终算它自己的。
  const sum = db.prepare(`SELECT COALESCE(SUM(COALESCE(charged_micro, reserved_micro)), 0) AS spent
    FROM background_cost_calls
    WHERE (day = @period OR month = @period)
    AND (@subject IS NULL OR subject = @subject)
    AND (@subject IS NOT NULL OR @pool IS NULL OR pool = @pool)
    AND (@discoveryOnly < 0
      OR (@discoveryOnly = 1 AND purpose IN ('discovery_candidate_v1','discovery_verify_v1','discovery_topic_v1'))
      OR (@discoveryOnly = 0 AND purpose NOT IN ('discovery_candidate_v1','discovery_verify_v1','discovery_topic_v1')))`);
  const insert = db.prepare(`INSERT INTO background_cost_calls
    (id, subject, day, month, purpose, reserved_micro, created_at, pool) VALUES (?, ?, ?, ?, ?, ?, ?, ?)`);
  const settle = db.prepare(`UPDATE background_cost_calls SET charged_micro = ? WHERE id = ? AND charged_micro IS NULL`);

  const poolOf = (subject) => (devPoolEnabled && isDevSubject(subject) ? "dev" : "prod");

  function limits(subject, isDiscovery, pool) {
    const p = periods(now());
    const caps = pool === "dev" ? config.dev : config;
    return [
      [subject, p.day, isDiscovery ? caps.discoveryDailyCNY : caps.dailyCNY, p.resetDay, isDiscovery ? 1 : 0],
      [subject, p.month, isDiscovery ? caps.discoveryMonthlyCNY : caps.monthlyCNY, p.resetMonth, isDiscovery ? 1 : 0],
      [null, p.day, caps.globalDailyCNY, p.resetDay, -1],
      [null, p.month, caps.globalMonthlyCNY, p.resetMonth, -1],
    ];
  }

  function checkBudget(subject, amount, isDiscovery, pool) {
    for (const [owner, period, cny, reset, discoveryOnly] of limits(subject, isDiscovery, pool)) {
      const spent = sum.get({ subject: owner, period, discoveryOnly, pool: devPoolEnabled ? pool : null }).spent;
      if (spent + amount > micro(cny)) {
        // scope 说明撞的是哪一档：主体日/主体月/全站日/全站月。
        // 日额度 ≠ 月积分——客户端据此决定等到次日还是下月，不能把四种 429 混成「额度用尽」。
        const isMonth = period.length === 7;
        throw new GatewayError("BACKGROUND_BUDGET_EXCEEDED", "Background budget exceeded", 429, {
          resetAt: new Date(reset).toISOString(),
          scope: owner === null ? (isMonth ? "global_month" : "global_day") : (isMonth ? "subject_month" : "subject_day"),
        });
      }
    }
  }

  const reserve = db.transaction((request) => {
    const subject = scope.getStore();
    if (!subject) throw new GatewayError("BACKGROUND_CONTEXT_REQUIRED", "Missing cost subject", 503);
    const bytes = Buffer.byteLength(JSON.stringify(request.messages ?? []));
    if (bytes > config.maxInputBytes) {
      throw new GatewayError("BACKGROUND_INPUT_TOO_LARGE", "Background context exceeds limit", 413);
    }
    if (!Number.isSafeInteger(request.maxTokens) || request.maxTokens <= 0) {
      throw new GatewayError("BACKGROUND_CONTEXT_REQUIRED", "Missing output limit", 503);
    }
    // UTF-8 字节数是文本 token 的保守上界；另留消息协议开销，不依赖中文字符估算。
    const reserved = Math.ceil((bytes + 64 * ((request.messages?.length ?? 0) + 1))
      * config.inputPerMillionCNY + request.maxTokens * config.outputPerMillionCNY);
    const pool = poolOf(subject);
    checkBudget(subject, reserved, DISCOVERY_POOL_PURPOSES.has(request.purpose), pool);
    const id = randomUUID();
    const p = periods(now());
    insert.run(id, subject, p.day, p.month, request.purpose, reserved, now(), pool);
    return id;
  });

  function finish(id, usage) {
    // 超时、断流或缺 usage 可能已经计费，保留完整预留；重启后也不能退回预算。
    if (!validTokens(usage?.prompt_tokens) || !validTokens(usage?.completion_tokens)) return;
    const cached = Math.min(usage.prompt_tokens, Math.max(0,
      Number(usage.prompt_cache_hit_tokens ?? usage.prompt_tokens_details?.cached_tokens) || 0));
    const charged = Math.ceil((usage.prompt_tokens - cached) * config.inputPerMillionCNY
      + cached * config.cachedPerMillionCNY + usage.completion_tokens * config.outputPerMillionCNY);
    // reasoning_tokens 属于 completion_tokens，不能重复收费。
    settle.run(charged, id);
  }

  function wrapProvider(provider) {
    const wrapped = { ...provider };
    for (const method of ["complete", "completeViaStream"]) {
      if (typeof provider[method] !== "function") continue;
      wrapped[method] = async (request) => {
        if (!BACKGROUND_PURPOSES.has(request.purpose)) return provider[method](request);
        const id = reserve.immediate(request);
        const result = await provider[method](request);
        finish(id, result?.usage);
        return result;
      };
    }
    if (typeof provider.stream === "function") {
      wrapped.stream = async function* (request) {
        if (!BACKGROUND_PURPOSES.has(request.purpose)) { yield* provider.stream(request); return; }
        const id = reserve.immediate(request);
        let pending = "";
        let usage;
        try {
          for await (const chunk of provider.stream(request)) {
            if (typeof chunk === "string") {
              pending += chunk;
              let newline;
              while ((newline = pending.indexOf("\n")) !== -1) {
                const line = pending.slice(0, newline).trim();
                pending = pending.slice(newline + 1);
                if (line.startsWith("data:")) {
                  try { usage = JSON.parse(line.slice(5)).usage ?? usage; } catch { /* 非 JSON 结束帧 */ }
                }
              }
            } else { usage = chunk?.usage ?? usage; }
            yield chunk;
          }
        } finally { finish(id, usage); }
      };
    }
    return wrapped;
  }

  const upsertAttempt = db.prepare(`INSERT OR REPLACE INTO background_brief_attempts (fingerprint, retry_at, acquired_at)
    VALUES (?, ?, ?)`);
  const markAttemptCooling = db.prepare(`UPDATE background_brief_attempts SET retry_at = ?, acquired_at = NULL
    WHERE fingerprint = ?`);
  const releaseAttempt = db.prepare("DELETE FROM background_brief_attempts WHERE fingerprint = ?");
  const acquireAttempt = db.transaction((fingerprint, pausedUntil, kind) => {
    const row = db.prepare("SELECT retry_at, acquired_at FROM background_brief_attempts WHERE fingerprint = ?").get(fingerprint);
    if (row?.retry_at > now()) {
      // 占位仍在有效期内 = 同一证据已有一次执行在跑：这是「处理中」不是「冷却」。
      // 返回 409 让客户端短暂退避后重试（届时命中重放缓存，不再付费），而不是按 24 小时去睡。
      if (row.acquired_at != null && now() - row.acquired_at < BRIEF_INFLIGHT_WINDOW_MS) {
        throw new GatewayError("OPERATION_IN_PROGRESS", "Unchanged evidence is already being processed", 409);
      }
      throw new GatewayError("BACKGROUND_RETRY_DEFERRED", "Unchanged evidence is cooling down", 429, {
        resetAt: new Date(row.retry_at).toISOString(),
      });
    }
    if (pausedUntil > now()) {
      throw new GatewayError("BACKGROUND_RETRY_DEFERRED", "Repeated invalid thought outputs", 429, {
        scope: kind, resetAt: new Date(pausedUntil).toISOString(),
      });
    }
    // 进程崩溃也保持冷却，避免启动后立即重放：占位先按上界写，成功即删、失败改写为真实冷却。
    upsertAttempt.run(fingerprint, now() + 86400_000, now());
  });

  // 单份证据的冷却持久化。跨不同输入的短暂停顿只记近期时间，不保留请求正文。
  // 同主体、同用途 5 分钟内连续 3 次无效才暂停，放过单个坏主题和其他后台任务。
  const invalidStreaks = new Map();
  const windowMs = 5 * 60_000;
  const pauseMs = 15 * 60_000;
  function noteInvalid(key) {
    const time = now();
    const prior = invalidStreaks.get(key);
    // 第三次失败时可能还有请求在途，迟到的失败不能把暂停覆盖回计数状态。
    if (prior?.pausedUntil > time) return;
    const recent = (prior?.times ?? []).filter(t => time - t < windowMs);
    recent.push(time);
    invalidStreaks.delete(key);
    if (invalidStreaks.size >= 4096) invalidStreaks.delete(invalidStreaks.keys().next().value);
    invalidStreaks.set(key, recent.length >= 3
      ? { times: [], pausedUntil: time + pauseMs }
      : { times: recent, pausedUntil: 0 });
  }

  // 想法语义关联的滚动失败观测（2026-12-21 执行包 A · 3.3）。上面的「5 分钟连续 3 次」
  // 会被中间一次成功清空，失败-成功-失败-成功…的设备可以无限花钱；这里按时间窗累计，
  // 成功只滑出旧记录、不清空累计。默认 shadow：只计数、只出统计，不改变任何用户的行为。
  // 键 = 主体 × 池（dev/prod）× 用途，开发池与生产池互不影响；缓存重放、被拒、取消不计入。
  const rolling = new Map();
  const rollingStats = { shadowPauses: 0, enforcedPauses: 0 };
  const rollingGuard = config.relateRollingGuard ?? { mode: "off" };
  const rollingEnabled = rollingGuard.mode === "shadow" || rollingGuard.mode === "enforce";

  function noteRolling(group, invalid) {
    const time = now();
    const prior = rolling.get(group);
    const items = (prior?.items ?? []).filter((item) => time - item.at < rollingGuard.windowMs);
    items.push({ at: time, invalid });
    rolling.delete(group);
    if (rolling.size >= 4096) rolling.delete(rolling.keys().next().value);
    const entry = { items, pausedUntil: prior?.pausedUntil ?? 0, shadowUntil: prior?.shadowUntil ?? 0 };
    {
      // 每次真实调用后都评估（成功也可能恰好凑满「最少调用数」）；同一轮暂停/建议期内不重复计数
      const invalidCount = items.filter((item) => item.invalid).length;
      const triggered = items.length >= rollingGuard.minCalls && invalidCount >= rollingGuard.minInvalid
        && invalidCount / items.length >= rollingGuard.minInvalidRatio;
      if (triggered && !(entry.pausedUntil > time) && !(entry.shadowUntil > time)) {
        if (rollingGuard.mode === "enforce") {
          entry.pausedUntil = time + rollingGuard.pauseMs;
          rollingStats.enforcedPauses += 1;
        } else {
          entry.shadowUntil = time + rollingGuard.pauseMs;
          rollingStats.shadowPauses += 1;
        }
      }
    }
    rolling.set(group, entry);
  }

  async function thoughtAttempt(kind, key, action) {
    const subject = scope.getStore() ?? key[0];
    const rollingGroup = kind === "semantic_relate" && rollingEnabled
      ? hash(JSON.stringify([subject, poolOf(subject), kind])) : null;
    if (rollingGroup && rolling.get(rollingGroup)?.pausedUntil > now()) {
      throw new GatewayError("BACKGROUND_RETRY_DEFERRED", "Repeated invalid thought outputs", 429, {
        scope: kind, resetAt: new Date(rolling.get(rollingGroup).pausedUntil).toISOString(),
      });
    }
    // 保留已部署的简报指纹，关联独立命名。两者都只将摘要写进原有冷却表。
    const parts = kind === "category_brief" ? key.slice(1) : [kind, ...key.slice(1)];
    const fingerprint = hash(JSON.stringify([subject, ...parts]));
    const group = hash(JSON.stringify([subject, kind]));
    acquireAttempt.immediate(fingerprint, invalidStreaks.get(group)?.pausedUntil, kind);
    try {
      const result = await action();
      releaseAttempt.run(fingerprint);
      // 缓存重放和审核推迟均不能证明模型已恢复。
      if (result?.usage?.inputTokens > 0 && !(invalidStreaks.get(group)?.pausedUntil > now())) {
        invalidStreaks.delete(group);
      }
      if (rollingGroup && result?.usage?.inputTokens > 0) noteRolling(rollingGroup, false);
      return result;
    } catch (error) {
      if (error.code === "MODEL_OUTPUT_INVALID" || error.code === "EMPTY_MODEL_RESPONSE") {
        markAttemptCooling.run(now() + 86400_000, fingerprint);
        noteInvalid(group);
        if (rollingGroup) noteRolling(rollingGroup, true);
      } else if (kind === "category_brief" && error.status !== 409 && error.status !== 429) {
        // 保留简报既有的上游故障等待。预算、并发冲突等拒绝不得转为证据冷却。
        markAttemptCooling.run(now() + 3600_000, fingerprint);
      } else {
        releaseAttempt.run(fingerprint);
      }
      throw error;
    }
  }

  return {
    run: (subject, action) => scope.run(subject, action),
    wrapProviders: (providers) => new Map([...providers].map(([name, provider]) => [name, wrapProvider(provider)])),
    // 云端 worker 后台任务（replay_digest 等）不经入口中间件、provider 请求
    // purpose 固定 agent_loop（不能整列进后台集合，会误伤主动深度分析）：
    // 在每次真实上游尝试前由调用方从已验证的任务归属解析 subject 并显式
    // 预留；request 需带 messages/maxTokens，purpose 仅供记账。
    reserveDirect: (subject, request) => scope.run(subject, () => reserve.immediate(request)),
    settleDirect: (id, usage) => finish(id, usage),
    checkIngress({ subject, userAgent, body }) {
      const build = /\bHolo\/(\d+)\b/i.exec(userAgent ?? "");
      if (build && Number(build[1]) < config.minBuild) {
        throw new GatewayError("BACKGROUND_CLIENT_UPDATE_REQUIRED", "Old background client blocked", 426);
      }
      if (Buffer.byteLength(JSON.stringify(body)) > config.maxInputBytes) {
        throw new GatewayError("BACKGROUND_INPUT_TOO_LARGE", "Background context exceeds limit", 413);
      }
      checkBudget(subject, 1, false, poolOf(subject));
    },
    briefAttempt: (key, action) => thoughtAttempt("category_brief", key, action),
    relateAttempt: (key, action) => thoughtAttempt("semantic_relate", key, action),
    // 滚动失败观测的状态（无主体、无标识）：groupCount = 当前在观测的主体×池×用途数量
    relateRollingStats: () => ({ ...rollingStats, mode: rollingGuard.mode ?? "off", groupCount: rolling.size }),
  };
}
