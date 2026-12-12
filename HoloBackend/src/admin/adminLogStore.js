import { randomUUID } from "node:crypto";

const DEFAULT_MAX_ENTRIES = 200;
const DEFAULT_MAX_DETAIL_CHARS = 20_000;
const LOG_RETENTION_DAYS = 30;
const HOT_CACHE_SIZE = 50;
// agent_loop 等模型正文可达数 KB，2000 会截断关键的 claims/toolRequests 部分。
// 调大到 50000 以支持 agent 调试；脱敏后仍受 logDetailMaxChars 兜底。
const CONTENT_CAPTURE_MAX_CHARS = 50000;

// 基础脱敏规则（低误伤）
const REDACTION_PATTERNS = [
  { regex: /[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}/g, replace: '[email]' },
  { regex: /1[3-9]\d{9}/g, replace: '[phone]' },
  { regex: /Bearer\s+[A-Za-z0-9\-._~+/]+=*/g, replace: 'Bearer [token]' },
  { regex: /(?:api[_-]?key|secret|token|password)\s*[:=]\s*["']?[A-Za-z0-9\-._~+/]{8,}/gi, replace: '[redacted]' },
  { regex: /\d{10,}/g, replace: '[number]' },
];

function redactText(text) {
  if (typeof text !== 'string') return text;
  let result = text;
  for (const { regex, replace } of REDACTION_PATTERNS) {
    result = result.replace(regex, replace);
  }
  return result;
}

/**
 * metadata_only 强制清单（想法自动整理 V2 隐私方案 §2.5）。
 * 服务器代码决定，客户端与管理员内容采集开关都不能解除：这些 purpose 的
 * 请求/响应承载用户想法正文与标签语义，日志只允许保留白名单元数据，
 * 在任何序列化、截断、缓存之前完成——禁止把正文传进来再指望后续正则抹掉。
 */
const DEFAULT_METADATA_ONLY_PURPOSES = [
  'thought_organization',
  'thought_tag_convergence',
  'thought_task_extraction',
  'thought_voice_summary',
  'thought_organize_a',
  'thought_organize_r',
  'thought_organize_b',
  // 通用个人情境（2026-09-06 方案 §12）：萃取/核验/请求准备承载原始记录正文，
  // planning 的输入含已筛选情境——一律 metadata_only，管理员开启抓取也不能放开正文。
  'personal_context_extraction',
  'personal_context_verification',
  'personal_context_request',
  'personal_context_planning',
  // Matter 对账（2026-09-11 方案 §12.3）：请求含 Matter 快照与用户消息，
  // 响应含状态变更建议——一律 metadata_only，标题/问题原文不落任何日志。
  'matter_reconciliation',
  // 任务分步推进（2026-09-25 实施规格 §11.4）：请求含任务正文/清单/障碍原话，
  // 响应含结果条件与步骤建议——一律 metadata_only，任务内容不落任何日志。
  'matter_execution_plan',
  // 截图识别（2026-09-09 方案 §5.1）与全能截图捕捉（2026-11-30）：请求含用户图片本体，
  // 识别完即弃，日志只留元数据（图片字节数/图型/置信度），任何情况下不落图片与聊天/想法正文。
  'vision_extraction',
  'vision_capture',
  // 目标共创（2026-09-17 完整开发计划任务 3）：请求含用户愿望原话与会话快照，
  // 响应含目标定义与行动建议——一律 metadata_only，原话/标题/草案不落任何日志。
  'goal_workshop',
  // 「今天减负」当日安排整理（2026-10-03 方案 §11.6）：请求含任务标题/日程/用户表达，
  // 响应含安排建议——一律 metadata_only，表达与任务正文不落任何日志。
  'today_relief_plan',
  // 想法语义关联 V3（2026-09-10 方案 §16.2）：请求含用户想法正文与主题代表片段，
  // 响应含逐字证据——一律 metadata_only，正文与证据不落任何日志/缓存/错误。
  'thought_semantic_relate_v1',
  // v2 双通道（2026-10-12）：请求额外携带类别定义与代表笔记，口径同 v1 一律 metadata_only。
  // 当前日志 purpose 仍记 v1（路由/预算挂靠未变），此处登记是把口径锁死为服务器级约束。
  'thought_semantic_relate_v2',
  // 归档类别理解器（2026-10-12 主题双通道·零打扰）：请求携带成员笔记片段与移出反证——
  // 一律 metadata_only，正文与证据不落任何日志。
  'thought_category_brief_v1',
  // 想法脉络核对（2026-11-16 想法方案 §6 C2）：请求含送审窗口正文，响应含双侧逐字证据
  // 与脉络卡标题/问题——一律 metadata_only，正文/证据/模型输出不落任何日志/缓存/错误。
  'thought_followup_v1',
  'thought_topic_name_v1',
  'thought_topic_summary_v1',
  // 想法按需洞察（2026-09-24 方案 §5.1）：请求含笔记原文，响应含观察/推测——
  // 一律 metadata_only，正文与回答不落任何日志。
  'thought_insight_v1',
  // 云端分析四通道（2026-09-10 健康域入快照拍板）：快照/回放素材含健康摘要等
  // 敏感数据，日志只允许 taskId/轮次/消息数等元数据；现状 request 本就不带内容，
  // 入清单是把口径锁死为服务器级约束——后续改代码也绕不开，健康数据不落日志。
  'cloud_deep_analysis',
  'cloud_period_replay',
  'cloud_context_plan',
  'cloud_replay_digest',
  // HoloAI「一个发现」两阶段（2026-10-23 实施包 03 §3.3）：请求含用户记录匿名材料，
  // 响应含候选/核验正文——一律 metadata_only，正文与 quote 不落任何日志/缓存/错误。
  'discovery_candidate_v1',
  'discovery_verify_v1',
  'today_daily_brief',
];

/** request 侧白名单：只有这些键允许进入 entry（metadata_only purpose）。 */
const METADATA_REQUEST_KEYS = new Set([
  'stage', 'messageCount', 'messageRoles', 'contentLength', 'responseFormat',
  'temperature', 'maxTokens', 'runId', 'stepId', 'catalogSize', 'anchorCount',
]);

/** response 侧白名单：状态性摘要键，无用户内容。 */
const METADATA_RESPONSE_KEYS = new Set([
  'stage', 'outcome', 'anchorCount', 'assignmentCount', 'catalogSize',
  'finishReason', 'idempotencyHit', 'status', 'runId', 'stepId',
  'labels', 'riskLevel',
  // 截图识别理解单的观测元数据（图型/置信度/交易笔数/任务数/想法存在性，无用户内容）
  'imageType', 'confidence', 'transactionCount', 'captureIntent', 'taskCount', 'hasThought',
  // 「一个发现」阶段结果计数（候选条数/核验条数，纯数字无内容）
  'resultCount',
]);

function pickWhitelist(value, allowedKeys) {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return null;
  const picked = {};
  let found = false;
  for (const [key, nested] of Object.entries(value)) {
    if (!allowedKeys.has(key)) continue;
    picked[key] = typeof nested === 'object' && nested !== null ? null : nested;
    found = true;
  }
  return found ? picked : null;
}

/** metadata_only purpose 的错误摘要：只留 code/status，message 可能携带上游 echo 的内容片段。 */
function metadataErrorSummary(error) {
  if (!error || typeof error !== 'object') return null;
  return {
    code: typeof error.code === 'string' ? error.code : 'UNKNOWN',
    ...(Number.isFinite(error.status) ? { status: error.status } : {}),
  };
}

export function createAdminLogStore(options = {}) {
  const maxEntries = positiveNumber(options.maxEntries, DEFAULT_MAX_ENTRIES);
  const maxDetailChars = positiveNumber(options.maxDetailChars, DEFAULT_MAX_DETAIL_CHARS);
  const db = options.db ?? null;
  const contentCaptureEnabled = options.contentCaptureEnabled ?? false;
  const metadataOnlyPurposes = new Set(
    options.forceMetadataOnlyPurposes ?? DEFAULT_METADATA_ONLY_PURPOSES,
  );
  const isMetadataOnly = (purpose) => metadataOnlyPurposes.has(purpose);

  // 内存热缓存（最近 50 条完整记录，用于快速访问）
  const hotCache = [];

  // SQLite prepared statements（延迟初始化）
  let stmts = null;
  function getStmts() {
    if (stmts || !db) return stmts;
    stmts = {
      insertLog: db.prepare(`
        INSERT INTO ai_call_logs (device_id, call_type, purpose, provider, model, is_stream,
          prompt_type, prompt_version, request_summary, response_summary,
          redaction_applied, content_capture_enabled, asr_file_type, asr_result_length, session_id)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      `),
      updateLog: db.prepare(`
        UPDATE ai_call_logs SET
          duration_ms = ?,
          error_message = ?,
          response_summary = ?,
          asr_result_length = ?,
          prompt_tokens = COALESCE(?, prompt_tokens),
          completion_tokens = COALESCE(?, completion_tokens),
          cached_tokens = COALESCE(?, cached_tokens),
          reasoning_tokens = COALESCE(?, reasoning_tokens),
          replay_source = COALESCE(?, replay_source)
        WHERE rowid = ?
      `),
      listLogs: db.prepare(`
        SELECT id, device_id, call_type, purpose, provider, model, is_stream,
          duration_ms, error_message, asr_file_type, asr_result_length, session_id, created_at
        FROM ai_call_logs ORDER BY id DESC LIMIT ?
      `),
      getLog: db.prepare(`
        SELECT * FROM ai_call_logs WHERE id = ?
      `),
      cleanup: db.prepare(`
        DELETE FROM ai_call_logs WHERE created_at < datetime('now', '-${LOG_RETENTION_DAYS} days')
      `),
    };
    return stmts;
  }

  function startAiCall(input) {
    const now = new Date();
    const callType = input.request?.asr ? 'asr' : 'chat';
    const id = randomUUID();
    const forceMeta = isMetadataOnly(input.purpose);

    // 构建请求/响应摘要
    let requestSummary = null;
    if (!forceMeta && contentCaptureEnabled && input.request && !input.request?.asr) {
      requestSummary = truncateText(
        redactText(JSON.stringify(input.request)),
        CONTENT_CAPTURE_MAX_CHARS
      );
    }

    const entry = {
      id,
      type: callType === 'asr' ? 'asr.transcriptions' : 'ai.chat.completions',
      status: 'pending',
      startedAt: now.toISOString(),
      finishedAt: null,
      durationMs: null,
      deviceId: input.deviceId,
      purpose: input.purpose,
      provider: input.provider,
      model: input.model,
      stream: input.stream,
      // metadata_only purpose：白名单在 truncate/缓存之前执行，正文不进入 entry
      request: forceMeta
        ? pickWhitelist(input.request, METADATA_REQUEST_KEYS)
        : truncateDeep(input.request, maxDetailChars),
      response: null,
      error: null,
      asrFileType: input.asrFileType ?? null,
      asrResultLength: null,
    };

    // 内存缓存
    hotCache.unshift(entry);
    if (hotCache.length > HOT_CACHE_SIZE) hotCache.length = HOT_CACHE_SIZE;

    // SQLite 持久化
    const s = getStmts();
    if (s) {
      try {
        const result = s.insertLog.run(
          input.deviceId,
          callType,
          input.purpose ?? null,
          input.provider ?? null,
          input.model ?? null,
          input.stream ? 1 : 0,
          input.promptType ?? null,
          input.promptVersion ?? null,
          requestSummary,
          null, // response_summary — 调用完成后填充
          forceMeta ? 0 : (contentCaptureEnabled ? 1 : 0),
          forceMeta ? 0 : (contentCaptureEnabled ? 1 : 0),
          input.asrFileType ?? null,
          null, // asr_result_length — 调用完成后填充
          // 会话关联键（2026-10-19 前后端链路打通）：与 product_events / request_logs 同列对齐
          input.sessionId ?? null
        );
        entry._rowId = result.lastInsertRowid;
      } catch (err) {
        console.error('[AdminLogStore] SQLite insert 失败:', err.message);
      }
    }

    return entry.id;
  }

  function finishAiCall(id, result) {
    const entry = hotCache.find((item) => item.id === id);
    if (!entry) return;
    const forceMeta = isMetadataOnly(entry.purpose);

    const now = new Date();
    entry.status = result.status;
    entry.finishedAt = now.toISOString();
    entry.durationMs = now.getTime() - Date.parse(entry.startedAt);
    entry.response = forceMeta
      ? pickWhitelist(result.response, METADATA_RESPONSE_KEYS)
      : (result.response == null ? null : truncateDeep(result.response, maxDetailChars));
    entry.error = forceMeta
      ? metadataErrorSummary(result.error)
      : (result.error == null ? null : truncateDeep(result.error, maxDetailChars));

    if (result.asrResultLength != null) {
      entry.asrResultLength = result.asrResultLength;
    }

    // token 用量独立落列（成本计量）：上游 usage 形状
    // { prompt_tokens, completion_tokens, prompt_tokens_details:{cached_tokens}, completion_tokens_details:{reasoning_tokens} }
    // 截断的响应摘要拿不到 usage，这里必须在流结束时从内存里传进来才不丢。
    const usage = normalizeUsage(result.usage);
    if (usage) entry.usage = {
      ...usage, ...entry.usage,
      ...Object.fromEntries(Object.entries(usage).filter(([, value]) => value != null)),
    };

    // SQLite 更新
    const s = getStmts();
    if (s && entry._rowId) {
      try {
        let responseSummary = null;
        if (!forceMeta && contentCaptureEnabled && result.response) {
          responseSummary = truncateText(
            redactText(JSON.stringify(result.response)),
            CONTENT_CAPTURE_MAX_CHARS
          );
        }
        s.updateLog.run(
          entry.durationMs,
          entry.error ? JSON.stringify(entry.error) : null,
          responseSummary,
          entry.asrResultLength ?? null,
          usage?.promptTokens ?? null,
          usage?.completionTokens ?? null,
          usage?.cachedTokens ?? null,
          usage?.reasoningTokens ?? null,
          result.replaySource ?? null,
          entry._rowId
        );
      } catch (err) {
        console.error('[AdminLogStore] SQLite update 失败:', err.message);
      }
    }
  }

  /** 上游 usage → 落库形状；非对象或全空返回 null */
  function normalizeUsage(usage) {
    if (!usage || typeof usage !== 'object') return null;
    const promptTokens = positiveInt(usage.prompt_tokens);
    const completionTokens = positiveInt(usage.completion_tokens);
    if (promptTokens == null && completionTokens == null) return null;
    return {
      promptTokens,
      completionTokens,
      cachedTokens: positiveInt(usage.prompt_tokens_details?.cached_tokens),
      reasoningTokens: positiveInt(usage.completion_tokens_details?.reasoning_tokens),
    };
  }

  function positiveInt(value) {
    return Number.isFinite(value) && value >= 0 ? Math.round(value) : null;
  }

  function list() {
    const results = [];
    const seenIds = new Set();

    // 先从热缓存获取最近记录
    for (const entry of hotCache) {
      seenIds.add(entry.id);
      if (entry._rowId != null) {
        seenIds.add(String(entry._rowId));
      }
      results.push({
        id: entry.id,
        type: entry.type,
        status: entry.status,
        startedAt: entry.startedAt,
        finishedAt: entry.finishedAt,
        durationMs: entry.durationMs,
        deviceId: entry.deviceId,
        purpose: entry.purpose,
        provider: entry.provider,
        model: entry.model,
        stream: entry.stream,
        errorCode: entry.error?.code ?? null,
        asrFileType: entry.asrFileType ?? null,
        asrResultLength: entry.asrResultLength ?? null,
      });
    }

    // 再从 SQLite 补充热缓存没有的旧记录
    const s = getStmts();
    if (s) {
      try {
        const rows = s.listLogs.all(maxEntries);
        for (const row of rows) {
          const id = String(row.id);
          if (!seenIds.has(id)) {
            results.push({
              id,
              type: row.call_type === 'asr' ? 'asr.transcriptions' : 'ai.chat.completions',
              status: row.error_message ? 'error' : 'success',
              startedAt: row.created_at,
              finishedAt: row.created_at,
              durationMs: row.duration_ms,
              deviceId: row.device_id,
              purpose: row.purpose,
              provider: row.provider,
              model: row.model,
              stream: row.is_stream === 1,
              errorCode: row.error_message ?? null,
              asrFileType: row.asr_file_type ?? null,
              asrResultLength: row.asr_result_length ?? null,
            });
          }
        }
      } catch (err) {
        console.error('[AdminLogStore] SQLite list 失败:', err.message);
      }
    }

    return results;
  }

  function get(id) {
    // 先查热缓存
    const cached = hotCache.find((entry) => entry.id === id);
    if (cached) return cached;

    // 再查 SQLite
    const s = getStmts();
    if (s) {
      try {
        const row = s.getLog.get(Number(id) || 0);
        if (!row) return null;
        return {
          id: String(row.id),
          type: row.call_type === 'asr' ? 'asr.transcriptions' : 'ai.chat.completions',
          status: row.error_message ? 'error' : (row.duration_ms != null ? 'success' : 'pending'),
          startedAt: row.created_at,
          finishedAt: row.created_at,
          durationMs: row.duration_ms,
          deviceId: row.device_id,
          purpose: row.purpose,
          provider: row.provider,
          model: row.model,
          stream: row.is_stream === 1,
          request: row.request_summary ? JSON.parse(row.request_summary) : null,
          response: row.response_summary ? JSON.parse(row.response_summary) : null,
          error: row.error_message ? JSON.parse(row.error_message) : null,
          usage: (row.prompt_tokens != null || row.completion_tokens != null) ? {
            promptTokens: row.prompt_tokens,
            completionTokens: row.completion_tokens,
            cachedTokens: row.cached_tokens,
            reasoningTokens: row.reasoning_tokens,
          } : null,
          asrFileType: row.asr_file_type ?? null,
          asrResultLength: row.asr_result_length ?? null,
        };
      } catch (err) {
        console.error('[AdminLogStore] SQLite get 失败:', err.message);
      }
    }

    return null;
  }

  /** 启动时清理过期日志 */
  function cleanup() {
    const s = getStmts();
    if (s) {
      try {
        const result = s.cleanup.run();
        if (result.changes > 0) {
          console.log(`[AdminLogStore] 清理 ${result.changes} 条过期日志`);
        }
      } catch (err) {
        console.error('[AdminLogStore] 清理过期日志失败:', err.message);
      }
    }
  }

  // 启动时自动清理
  cleanup();

  return {
    maxDetailChars,
    startAiCall,
    finishAiCall,
    list,
    get,
    cleanup,
  };
}

export function truncateText(value, maxChars) {
  if (typeof value !== "string" || value.length <= maxChars) {
    return value;
  }

  return `${value.slice(0, maxChars)}\n...[truncated ${value.length - maxChars} chars]`;
}

function truncateDeep(value, maxChars) {
  if (typeof value === "string") {
    return truncateText(value, maxChars);
  }

  if (Array.isArray(value)) {
    return value.map((item) => truncateDeep(item, maxChars));
  }

  if (value && typeof value === "object") {
    return Object.fromEntries(
      Object.entries(value).map(([key, nestedValue]) => [key, truncateDeep(nestedValue, maxChars)]),
    );
  }

  return value;
}

function positiveNumber(value, fallback) {
  return Number.isFinite(value) && value > 0 ? value : fallback;
}
