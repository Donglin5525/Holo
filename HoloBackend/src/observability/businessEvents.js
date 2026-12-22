/**
 * 业务事件与指标（2026-12-19 后端优化执行包 C1）。
 *
 * 目的：把「HTTP 请求成功」「模型调用成功」「业务任务成功」「客户端实际领取」四种计数分开，
 * 能解释一次任务失败在哪里，又不引入新的隐私风险。
 *
 * 隐私边界（与 A1 的安全投影同一思路，默认拒绝）：
 * - 只存受控枚举、小整数和耗时；不存任务号、设备号、标题、正文、引用、请求 JSON。
 * - 追踪关联用带密钥的摘要（task_key / subject_key），密钥来自服务端密钥，无法反推原值；
 *   只用于事件去重与「同一任务 / 同一设备」的计数，过期即聚合成日汇总后删除原事件。
 * - 写入失败、队列满、事件非法都只计数，绝不向业务路径抛错。
 */
import { createHmac, randomBytes, randomUUID } from "node:crypto";

import { describeError } from "../errors.js";

/** 受控标识：字母数字开头，含 _ . : / -，最长 64。 */
const CODE_PATTERN = /^[A-Za-z0-9][A-Za-z0-9_.:/-]{0,63}$/;
const code = (value) => (typeof value === "string" && CODE_PATTERN.test(value) ? value : null);
const integer = (value, max = Number.MAX_SAFE_INTEGER) =>
  Number.isSafeInteger(value) && value >= 0 && value <= max ? value : null;

/** 事件大类（固定枚举，不在表内的事件直接判非法）。 */
export const BUSINESS_EVENT_KINDS = new Set([
  "cloud_task", // 云端五类任务的生命周期
  "thought_request", // 想法三入口的准入结果
  "apple_link", // Apple 登录与跨设备绑定
]);

/**
 * 事件名（固定枚举）。正常序列：accepted → queued → running → upstream_attempt* → validated → completed
 * → fetched → persisted → acknowledged；异常分支：rejected / failed / cancelled / expired / discarded。
 */
export const BUSINESS_EVENT_NAMES = new Set([
  "accepted", "queued", "running", "upstream_attempt", "validated", "completed",
  "fetched", "persisted", "acknowledged",
  "rejected", "failed", "cancelled", "expired", "discarded",
  "link", "unlink",
]);

const COLUMNS = [
  "event_key", "kind", "name", "task_key", "subject_key", "task_type", "stage", "reason", "attempt",
  "duration_ms", "prompt_tokens", "completion_tokens", "cache_source", "billing_status", "platform",
  "channel", "pool", "app_version", "task_created_at_ms", "created_at_ms", "input_key",
];

/** 表结构的唯一真源：迁移文件引用这一份，测试建表也引用它。 */
export const BUSINESS_EVENTS_DDL = `
  CREATE TABLE IF NOT EXISTS business_events (
    event_key TEXT PRIMARY KEY,
    kind TEXT NOT NULL,
    name TEXT NOT NULL,
    task_key TEXT,
    subject_key TEXT,
    task_type TEXT,
    stage TEXT,
    reason TEXT,
    attempt INTEGER,
    duration_ms INTEGER,
    prompt_tokens INTEGER,
    completion_tokens INTEGER,
    cache_source TEXT,
    billing_status TEXT,
    platform TEXT,
    channel TEXT,
    pool TEXT,
    app_version TEXT,
    task_created_at_ms INTEGER,
    created_at_ms INTEGER NOT NULL
  );
  CREATE INDEX IF NOT EXISTS idx_business_events_kind_time ON business_events (kind, created_at_ms);
  CREATE INDEX IF NOT EXISTS idx_business_events_task ON business_events (task_key);
  CREATE TABLE IF NOT EXISTS business_event_rollups (
    day TEXT NOT NULL,
    kind TEXT NOT NULL,
    name TEXT NOT NULL,
    task_type TEXT NOT NULL,
    stage TEXT NOT NULL,
    reason TEXT NOT NULL,
    platform TEXT NOT NULL,
    channel TEXT NOT NULL,
    pool TEXT NOT NULL,
    event_count INTEGER NOT NULL,
    PRIMARY KEY (day, kind, name, task_type, stage, reason, platform, channel, pool)
  );
`;

export function createBusinessEventStore(db, { hashKey = randomBytes(32) } = {}) {
  const digest = (value) => createHmac("sha256", hashKey).update(String(value)).digest("hex").slice(0, 24);
  const insert = db.prepare(`
    INSERT OR IGNORE INTO business_events (${COLUMNS.join(", ")})
    VALUES (${COLUMNS.map(() => "?").join(", ")})
  `);
  return {
    digest,
    /** 事件键已存在时静默跳过（重放同一批事件不改变结果）。返回真正写入的行数。 */
    insertMany(rows) {
      return db.transaction(() => {
        let inserted = 0;
        for (const row of rows) inserted += insert.run(...COLUMNS.map((column) => row[column])).changes;
        return inserted;
      })();
    },
  };
}

/**
 * 把一条业务事件整理成可落库的行；缺必填字段或枚举非法时返回 null（调用方只计数）。
 * event 形状：
 *   { kind, name, taskId?, deviceId?, taskType?, stage?, reason?, attempt?, durationMs?,
 *     promptTokens?, completionTokens?, cacheSource?, billingStatus?, platform?, channel?,
 *     pool?, appVersion?, taskCreatedAtMs?, occurredAtMs?,
 *     inputFingerprint? }   // 请求内容的稳定指纹输入（如规范化 JSON）；只保存其带密钥摘要
 */
function toRow(event, store, nowMs) {
  if (!event || typeof event !== "object") return null;
  const kind = code(event.kind);
  const name = code(event.name);
  if (!kind || !name || !BUSINESS_EVENT_KINDS.has(kind) || !BUSINESS_EVENT_NAMES.has(name)) return null;

  const taskId = typeof event.taskId === "string" && event.taskId.length > 0 ? event.taskId : null;
  const attempt = integer(event.attempt, 1_000_000);
  // 同一任务的同一事件、同一尝试序号只记一次；没有任务号的事件各不相同，不去重
  const eventKey = taskId
    ? store.digest(`${taskId}|${name}|${attempt ?? 0}`)
    : randomUUID();
  const row = {
    event_key: eventKey,
    kind,
    name,
    task_key: taskId ? store.digest(`task|${taskId}`) : null,
    subject_key: typeof event.deviceId === "string" && event.deviceId.length > 0
      ? store.digest(`device|${event.deviceId}`)
      : null,
    task_type: code(event.taskType),
    stage: code(event.stage),
    reason: code(event.reason),
    attempt,
    duration_ms: integer(event.durationMs, 86_400_000),
    prompt_tokens: integer(event.promptTokens),
    completion_tokens: integer(event.completionTokens),
    cache_source: code(event.cacheSource),
    billing_status: code(event.billingStatus),
    platform: code(event.platform),
    channel: code(event.channel),
    pool: code(event.pool),
    app_version: code(event.appVersion),
    task_created_at_ms: integer(event.taskCreatedAtMs),
    created_at_ms: integer(event.occurredAtMs) ?? nowMs,
    // 只在摘要里保留「是不是同一份输入」，不保留输入本身
    input_key: typeof event.inputFingerprint === "string" && event.inputFingerprint.length > 0
      ? store.digest(`input|${event.inputFingerprint}`)
      : null,
  };
  return row;
}

/**
 * 事件记录器：进程内有界队列 + 批量落库。
 * record() 永不抛错；队列满时丢弃并计数；落库失败整批计数后丢弃，不重试（指标允许少量丢失，不允许拖住业务）。
 */
export function createBusinessEventRecorder(store, { now = Date.now, maxQueue = 1000, flushSize = 50 } = {}) {
  const queue = [];
  const counters = { recorded: 0, written: 0, dropped: 0, invalid: 0, flushFailures: 0 };
  let flushScheduled = false;

  function flush() {
    if (queue.length === 0) return 0;
    const batch = queue.splice(0, queue.length);
    try {
      const inserted = store.insertMany(batch);
      counters.written += inserted;
      return inserted;
    } catch (error) {
      counters.flushFailures += 1;
      counters.dropped += batch.length;
      console.warn("[BusinessEvents] 批量写入失败:", describeError(error));
      return 0;
    }
  }

  function scheduleFlush() {
    if (flushScheduled) return;
    flushScheduled = true;
    setImmediate(() => {
      flushScheduled = false;
      flush();
    });
  }

  function record(event) {
    try {
      const row = toRow(event, store, now());
      if (!row) {
        counters.invalid += 1;
        return false;
      }
      if (queue.length >= maxQueue) {
        counters.dropped += 1;
        return false;
      }
      queue.push(row);
      counters.recorded += 1;
      if (queue.length >= flushSize) flush();
      else scheduleFlush();
      return true;
    } catch {
      // 监控出口的任何异常都不得进入业务路径
      counters.invalid += 1;
      return false;
    }
  }

  return { record, flush, stats: () => ({ ...counters, queued: queue.length }) };
}

function percentile(sorted, ratio) {
  if (sorted.length === 0) return null;
  return sorted[Math.min(sorted.length - 1, Math.floor(ratio * sorted.length))];
}

function taskIsTerminal(names) {
  return names.has("completed") || names.has("failed") || names.has("cancelled") || names.has("expired");
}

/** 云任务指标：按任务聚合生命周期事件。分母只用去重后的任务。 */
function computeCloudTasks(db, nowMs, sinceMs, maturityMs) {
  const rows = db.prepare(`
    SELECT task_key, name, task_type, attempt, billing_status, platform, channel, pool, created_at_ms,
           prompt_tokens, completion_tokens, reason
    FROM business_events
    WHERE kind = 'cloud_task' AND task_key IS NOT NULL AND created_at_ms >= ?
  `).all(sinceMs);
  const tasks = new Map();
  for (const row of rows) {
    const task = tasks.get(row.task_key) ?? {
      names: new Set(), taskType: null, maxAttempt: 0, committed: 0, completedAt: null, firstAt: row.created_at_ms,
      promptTokens: 0, completionTokens: 0,
      // 首次输出为什么没有交付（2026-12-21 执行包 B）：rejected 事件的受控原因 → 次数
      rejections: {},
    };
    task.promptTokens += row.prompt_tokens ?? 0;
    task.completionTokens += row.completion_tokens ?? 0;
    task.names.add(row.name);
    task.taskType ??= row.task_type;
    task.maxAttempt = Math.max(task.maxAttempt, row.attempt ?? 0);
    if (row.billing_status === "committed") task.committed += 1;
    if (row.name === "rejected" && row.reason) task.rejections[row.reason] = (task.rejections[row.reason] ?? 0) + 1;
    if (row.name === "completed") task.completedAt = Math.max(task.completedAt ?? 0, row.created_at_ms);
    task.firstAt = Math.min(task.firstAt, row.created_at_ms);
    tasks.set(row.task_key, task);
  }

  const byType = {};
  let waiting = 0;
  let running = 0;
  let oldestWaitingMs = 0;
  for (const task of tasks.values()) {
    const type = task.taskType ?? "unknown";
    const entry = byType[type] ??= {
      accepted: 0, queued: 0, running: 0, completed: 0, failed: 0, cancelled: 0, expired: 0,
      terminalSuccess: { completed: 0, terminal: 0, rate: null, smallSample: false },
      delivery: { matured: 0, acknowledged: 0, confirmed: 0, confirmedByPersisted: 0, discarded: 0, unknown: 0, rate: null },
      retriedTasks: 0, maxAttempts: 0, duplicateChargeTasks: 0,
      // 输出未交付的原因分布（accepted/empty/invalid_json/invalid_schema.<字段组>…）；修复后交付的任务数
      outputRejections: {}, repairedTasks: 0,
      // 任务范围内上报的 Token 合计与「每个完成任务」的均值；事件未带用量时为 0，不代表免费
      tokens: { prompt: 0, completion: 0, perCompletedTask: null },
    };
    for (const name of ["accepted", "queued", "completed", "failed", "cancelled", "expired"]) {
      if (task.names.has(name)) entry[name] += 1;
    }
    const isTerminal = taskIsTerminal(task.names);
    if (task.names.has("completed")) {
      entry.terminalSuccess.completed += 1;
      entry.tokens.prompt += task.promptTokens;
      entry.tokens.completion += task.completionTokens;
    }
    if (task.names.has("completed") || task.names.has("failed")) entry.terminalSuccess.terminal += 1;
    if (task.names.has("completed")) {
      const matured = task.completedAt != null && task.completedAt <= nowMs - maturityMs;
      if (matured) {
        entry.delivery.matured += 1;
        // 处置是独立维度。成熟任务按落库、丢弃、未知互斥计数，旧客户端不推断成功。
        if (task.names.has("acknowledged")) entry.delivery.acknowledged += 1;
        if (task.names.has("persisted")) {
          entry.delivery.confirmed += 1;
          entry.delivery.confirmedByPersisted += 1;
        } else if (task.names.has("discarded")) entry.delivery.discarded += 1;
        else entry.delivery.unknown += 1;
      }
    }
    if (task.maxAttempt >= 2) entry.retriedTasks += 1;
    for (const [reason, count] of Object.entries(task.rejections)) {
      entry.outputRejections[reason] = (entry.outputRejections[reason] ?? 0) + count;
    }
    if (task.names.has("rejected") && task.names.has("validated")) entry.repairedTasks += 1;
    entry.maxAttempts = Math.max(entry.maxAttempts, task.maxAttempt);
    if (task.committed > 1) entry.duplicateChargeTasks += 1;
    if (!isTerminal) {
      if (task.names.has("running")) {
        running += 1;
        entry.running += 1;
      } else {
        waiting += 1;
        oldestWaitingMs = Math.max(oldestWaitingMs, nowMs - task.firstAt);
      }
    }
  }
  for (const entry of Object.values(byType)) {
    const { terminalSuccess, delivery } = entry;
    terminalSuccess.rate = terminalSuccess.terminal > 0
      ? Number((terminalSuccess.completed / terminalSuccess.terminal).toFixed(4)) : null;
    // 样本不足 20 个：先看绝对数，不对比率下结论
    terminalSuccess.smallSample = terminalSuccess.terminal < 20;
    delivery.rate = delivery.matured > 0 ? Number((delivery.confirmed / delivery.matured).toFixed(4)) : null;
    if (entry.terminalSuccess.completed > 0) {
      entry.tokens.perCompletedTask = {
        prompt: Math.round(entry.tokens.prompt / entry.terminalSuccess.completed),
        completion: Math.round(entry.tokens.completion / entry.terminalSuccess.completed),
      };
    }
  }
  return { tasks: tasks.size, byType, queue: { waiting, running, oldestWaitingMs } };
}

/** 模型调用指标：直接读 ai_call_logs 的结构化列（一次调用一行；重试分次各一行）。 */
function computeModelCalls(db, sqliteCutoff) {
  const rows = db.prepare(`
    SELECT purpose, duration_ms, error_message, prompt_tokens, completion_tokens, device_id,
           content_capture_enabled, created_at, candidate_count, schema_version, prompt_version
    FROM ai_call_logs WHERE created_at >= ?
  `).all(sqliteCutoff);
  const byPurpose = {};
  const candidateScale = {};
  let routeMismatch = 0;
  let contentCaptureFlagged = 0;
  // 候选规模档（迁移 #39 起有值；此前行为 null 归 unknown，不猜）
  const bucketOf = (count) => (count == null ? "unknown" : count <= 3 ? "1-3" : count <= 6 ? "4-6" : count <= 9 ? "7-9" : "10-12");
  for (const row of rows) {
    const purpose = row.purpose ?? "unknown";
    const entry = byPurpose[purpose] ??= {
      calls: 0, errors: 0, invalidOutputs: 0, quoteFailures: 0, upstreamStatus: {}, failureClass: {},
      durations: [], promptTokens: 0, completionTokens: 0, latest: [], errorDevices: new Map(),
      outputAtLimit: 0, promptVersions: {},
    };
    entry.calls += 1;
    if (row.candidate_count != null) {
      const scale = candidateScale[purpose] ??= {};
      const bucket = scale[bucketOf(row.candidate_count)] ??= {
        calls: 0, errors: 0, outputAtLimit: 0, promptTokens: 0, completionTokens: 0,
      };
      bucket.calls += 1;
      bucket.promptTokens += row.prompt_tokens ?? 0;
      bucket.completionTokens += row.completion_tokens ?? 0;
      if (row.error_message) {
        bucket.errors += 1;
        if (/output_truncated|output_at_limit/.test(row.error_message)) bucket.outputAtLimit += 1;
      }
    }
    if (row.content_capture_enabled === 1) contentCaptureFlagged += 1;
    entry.promptTokens += row.prompt_tokens ?? 0;
    entry.completionTokens += row.completion_tokens ?? 0;
    if (row.duration_ms != null && row.error_message == null) entry.durations.push(row.duration_ms);
    let error = null;
    if (row.error_message) {
      try { error = JSON.parse(row.error_message); } catch { error = null; }
      entry.errors += 1;
      const errorCode = typeof error?.code === "string" ? error.code : "UNREADABLE";
      if (errorCode.startsWith("MODEL_OUTPUT_INVALID")) entry.invalidOutputs += 1;
      if (/quote_not_verbatim|member_quote_invalid/.test(errorCode)) entry.quoteFailures += 1;
      // 触顶/截断（2026-12-21 执行包 A）：错误码里的受控分类，回答「是截断还是结构不合法」
      if (/output_truncated|output_at_limit/.test(errorCode)) entry.outputAtLimit = (entry.outputAtLimit ?? 0) + 1;
      if (Number.isInteger(error?.upstreamStatus)) {
        entry.upstreamStatus[error.upstreamStatus] = (entry.upstreamStatus[error.upstreamStatus] ?? 0) + 1;
        // 实际通道错配：云任务用途收到上游 400 / 404（模型名不被该供应商接受）
        if (purpose.startsWith("cloud_") && (error.upstreamStatus === 400 || error.upstreamStatus === 404)) routeMismatch += 1;
      }
      if (typeof error?.failureClass === "string") {
        entry.failureClass[error.failureClass] = (entry.failureClass[error.failureClass] ?? 0) + 1;
      }
    }
    // 连续失败判定只看最近 3 次：按时间升序保留最近 3 条的错误标记与是否同一设备
    entry.latest.push({ error: Boolean(row.error_message), device: row.device_id });
    if (entry.latest.length > 3) entry.latest.shift();
    // Prompt 版本分布（回答「哪个版本出现异常」）；只记版本号与计数
    if (row.prompt_version != null) {
      entry.promptVersions[String(row.prompt_version)] = (entry.promptVersions[String(row.prompt_version)] ?? 0) + 1;
    }
    // 失败是否集中在单台设备：最大单设备错误数 / 总错误数（只出比例，不出设备标识）
    if (row.error_message) {
      entry.errorDevices.set(row.device_id, (entry.errorDevices.get(row.device_id) ?? 0) + 1);
    }
  }
  const consecutiveFailures = [];
  for (const [purpose, entry] of Object.entries(byPurpose)) {
    entry.durations.sort((a, b) => a - b);
    entry.p50Ms = percentile(entry.durations, 0.5);
    const topDeviceErrors = Math.max(0, ...entry.errorDevices.values());
    entry.errorTopDeviceShare = entry.errors > 0 ? Number((topDeviceErrors / entry.errors).toFixed(4)) : null;
    delete entry.errorDevices;
    entry.p95Ms = percentile(entry.durations, 0.9);
    if (candidateScale[purpose]) {
      entry.byCandidateScale = Object.fromEntries(Object.entries(candidateScale[purpose]).map(([bucket, value]) => [bucket, {
        ...value,
        errorRate: value.calls > 0 ? Number((value.errors / value.calls).toFixed(4)) : null,
        smallSample: value.calls < 30,
      }]));
    }
    const devices = new Set(entry.latest.map((item) => item.device));
    if (entry.latest.length >= 3 && entry.latest.every((item) => item.error)) {
      consecutiveFailures.push({ purpose, deviceConcentrated: devices.size === 1 });
    }
    delete entry.durations;
    delete entry.latest;
  }
  return { byPurpose, routeMismatch, contentCaptureFlagged, consecutiveFailures };
}

/** HTTP 请求指标：一次进入路由算一次，按 method + 路由模板分组；200 只代表这一跳成功。 */
function computeHttp(db, sqliteCutoff) {
  const rows = db.prepare(`
    SELECT method, path, status_code, COUNT(*) AS count FROM request_logs
    WHERE created_at >= ? GROUP BY method, path, status_code
  `).all(sqliteCutoff);
  const byRoute = {};
  for (const row of rows) {
    const key = `${row.method} ${row.path}`;
    const entry = byRoute[key] ??= { total: 0, ok: 0, clientError: 0, serverError: 0, cancelled: 0 };
    entry.total += row.count;
    if (row.status_code >= 200 && row.status_code < 300) entry.ok += row.count;
    else if (row.status_code === 499) entry.cancelled += row.count;
    else if (row.status_code >= 500) entry.serverError += row.count;
    else if (row.status_code >= 400) entry.clientError += row.count;
  }
  return { byRoute, unmatched: byRoute["GET (unmatched)"]?.total ?? 0 };
}

function computeLabeled(db, kind, sinceMs) {
  const rows = db.prepare(`
    SELECT name, task_type, stage, reason, platform, app_version, COUNT(*) AS count
    FROM business_events WHERE kind = ? AND created_at_ms >= ?
    GROUP BY name, task_type, stage, reason, platform, app_version
  `).all(kind, sinceMs);
  const byName = {};
  const byReason = {};
  const byPlatform = {};
  for (const row of rows) {
    byName[row.name] = (byName[row.name] ?? 0) + row.count;
    const reason = row.reason ?? "none";
    byReason[reason] = (byReason[reason] ?? 0) + row.count;
    const platform = row.platform ?? "unknown";
    byPlatform[platform] = (byPlatform[platform] ?? 0) + row.count;
  }
  return { total: rows.reduce((sum, row) => sum + row.count, 0), byName, byReason, byPlatform };
}

/**
 * 想法请求：拒绝分布 + 重复拒绝率。
 * 重复拒绝率 = 同一主体、同一输入摘要、同一版本的拒绝里「第 2 次及以后」的次数 / 带输入摘要的拒绝总次数。
 * 没有输入摘要的拒绝只进分布、不进比率（分母为空时比率为 null，不填 0）。
 */
function computeThoughtRequests(db, sinceMs) {
  const base = computeLabeled(db, "thought_request", sinceMs);
  const rows = db.prepare(`
    SELECT subject_key, input_key, app_version, COUNT(*) AS count FROM business_events
    WHERE kind = 'thought_request' AND name = 'rejected' AND input_key IS NOT NULL AND created_at_ms >= ?
    GROUP BY subject_key, input_key, app_version
  `).all(sinceMs);
  let withInputKey = 0;
  let repeated = 0;
  const byVersion = {};
  for (const row of rows) {
    withInputKey += row.count;
    repeated += Math.max(0, row.count - 1);
    const version = row.app_version ?? "unknown";
    byVersion[version] = (byVersion[version] ?? 0) + row.count;
  }
  return {
    ...base,
    rejection: {
      withInputKey,
      repeated,
      repeatRate: withInputKey > 0 ? Number((repeated / withInputKey).toFixed(4)) : null,
      smallSample: withInputKey < 20,
      byVersion,
    },
  };
}

/**
 * 计算业务指标快照。全部为聚合结果，不返回任何 task_key / subject_key / 设备号。
 * runtime：各运行组件的 stats() 与上一次采样的队列等待数（用于「连续两个采样点增长」）。
 */
export function computeBusinessMetrics(db, {
  nowMs = Date.now(),
  sinceMs = nowMs - 24 * 3600 * 1000,
  maturityMs = 24 * 3600 * 1000,
  runtime = {},
} = {}) {
  const sqliteCutoff = new Date(sinceMs).toISOString().slice(0, 19).replace("T", " ");
  const cloudTasks = computeCloudTasks(db, nowMs, sinceMs, maturityMs);
  const modelCalls = computeModelCalls(db, sqliteCutoff);
  const http = computeHttp(db, sqliteCutoff);
  const thoughtRequests = computeThoughtRequests(db, sinceMs);
  const appleLink = computeLabeled(db, "apple_link", sinceMs);
  const reliability = {
    requestLogDropped: runtime.requestLogger?.()?.dropped ?? null,
    requestLogFlushFailures: runtime.requestLogger?.()?.flushFailures ?? null,
    aiLogWriteFailures: runtime.adminLogStore?.()?.dbWriteFailures ?? null,
    eventQueue: runtime.businessEvents?.() ?? null,
    cloudScheduler: runtime.cloudScheduler?.() ?? null,
    logRetention: runtime.logRetention?.() ?? null,
    // 备份年龄与恢复耗时在 D2 提供之前为未知，不填 0
    backupAgeHours: null,
    backupAgeKnown: false,
    // 想法预算悬挂预留与迟到结算拒绝（2026-12-21 执行包 D）：纯计数与金额，无标识
    thoughtBudget: runtime.thoughtBudget?.() ?? null,
    // 想法关联滚动失败观测（A · 3.3）：模式、影子/实际暂停次数、在观测主体数
    relateRollingGuard: runtime.relateRollingGuard?.() ?? null,
  };

  const alerts = [];
  if (modelCalls.routeMismatch > 0) {
    alerts.push({ level: "stop", name: "route_mismatch", value: modelCalls.routeMismatch,
      message: "云任务收到上游 400/404，疑似实际通道错配；出现 1 次即停止扩大范围" });
  }
  if (modelCalls.contentCaptureFlagged > 0) {
    alerts.push({ level: "stop", name: "content_capture_flagged", value: modelCalls.contentCaptureFlagged,
      message: "AI 调用日志出现正文采集标记；任一敏感样例可见即停止扩大范围" });
  }
  const duplicateCharge = Object.values(cloudTasks.byType).reduce((sum, entry) => sum + entry.duplicateChargeTasks, 0);
  if (duplicateCharge > 0) {
    alerts.push({ level: "stop", name: "duplicate_charge", value: duplicateCharge,
      message: "同一任务出现多次已提交计费；出现 1 次即停止扩大范围" });
  }
  for (const item of modelCalls.consecutiveFailures) {
    alerts.push({ level: "warn", name: "consecutive_failures", purpose: item.purpose,
      deviceConcentrated: item.deviceConcentrated,
      message: `用途 ${item.purpose} 最近 3 次调用全部失败${item.deviceConcentrated ? "（集中于同一设备）" : ""}` });
  }
  const previousWaiting = runtime.previousQueueWaiting ?? null;
  if (cloudTasks.queue.oldestWaitingMs > 5 * 60 * 1000) {
    const growing = previousWaiting != null && cloudTasks.queue.waiting > previousWaiting;
    alerts.push({ level: growing ? "warn" : "info", name: "queue_backlog", oldestWaitingMs: cloudTasks.queue.oldestWaitingMs,
      waiting: cloudTasks.queue.waiting, previousWaiting,
      message: growing ? "队列最老等待超过 5 分钟且连续两个采样点增长" : "队列最老等待超过 5 分钟（仅一个采样点，下次采样复核）" });
  }

  return {
    window: { since: new Date(sinceMs).toISOString(), until: new Date(nowMs).toISOString(), maturityMs },
    sampledAt: new Date(nowMs).toISOString(),
    // 口径说明：HTTP 按进入路由计；任务按去重后的 task_key 计；模型调用按 ai_call_logs 行计（重试分行）；确认按事件计
    countingBasis: {
      http: "request", task: "deduplicated_task", modelCall: "ai_call_log_row", confirmation: "event",
    },
    cloudTasks,
    modelCalls,
    http,
    thoughtRequests,
    appleLink,
    reliability,
    alerts,
  };
}

/**
 * 回卷：把早于 olderThanMs 的原事件聚合成「日 × 标签」计数后删除。
 * 汇总表不含 task_key / subject_key，追踪关联在保留期后彻底消失。
 */
export function rollupBusinessEvents(db, { olderThanMs, batchLimit = 2000, maxBatches = 50 }) {
  const cutoff = olderThanMs;
  db.prepare(`
    INSERT INTO business_event_rollups (day, kind, name, task_type, stage, reason, platform, channel, pool, event_count)
    SELECT strftime('%Y-%m-%d', created_at_ms / 1000, 'unixepoch'), kind, name,
           COALESCE(task_type, ''), COALESCE(stage, ''), COALESCE(reason, ''),
           COALESCE(platform, ''), COALESCE(channel, ''), COALESCE(pool, ''), COUNT(*)
    FROM business_events WHERE created_at_ms < ?
    GROUP BY 1, 2, 3, 4, 5, 6, 7, 8, 9
    ON CONFLICT(day, kind, name, task_type, stage, reason, platform, channel, pool)
    DO UPDATE SET event_count = event_count + excluded.event_count
  `).run(cutoff);
  const deleteBatch = db.prepare(
    "DELETE FROM business_events WHERE rowid IN (SELECT rowid FROM business_events WHERE created_at_ms < ? LIMIT ?)",
  );
  let deleted = 0;
  for (let batch = 0; batch < maxBatches; batch += 1) {
    const changes = db.transaction(() => deleteBatch.run(cutoff, batchLimit).changes)();
    deleted += changes;
    if (changes < batchLimit) break;
  }
  return deleted;
}
