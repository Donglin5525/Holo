import { randomUUID } from "node:crypto";

import { deleteExpiredRows } from "../db/logRetention.js";
import { describeError } from "../errors.js";
import {
  LEGACY_ERROR_UNREADABLE,
  normalizeUsage,
  projectErrorMeta,
  projectRequestMeta,
  projectResponseMeta,
} from "./aiCallLogProjection.js";

const DEFAULT_MAX_ENTRIES = 200;
const DEFAULT_MAX_DETAIL_CHARS = 20_000;
const LOG_RETENTION_DAYS = 30;
const HOT_CACHE_SIZE = 50;
// 未完成调用索引的软上限与最长保留时长（正常调用的收尾会把记录移除，这里只防泄漏）
const PENDING_INDEX_SOFT_LIMIT = 256;
const PENDING_MAX_AGE_MS = 3600_000;
// 仅本地合成调试的正文采集模式使用：模型正文可达数 KB，调大到 50000 以免截断关键部分。
const CONTENT_CAPTURE_MAX_CHARS = 50000;
// 阶段耗时的固定键（与 aiCallLogProjection 的 STAGE_MS_RULES 一致）
const STAGE_MS_KEYS = ["receive", "preprocess", "moderate", "model", "validate"];

// 仅本地合成调试模式使用的脱敏规则（低误伤）；默认的元数据路径不保留正文，无需脱敏。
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
 * 即使在本地合成调试模式下也不允许采集正文的 purpose（第二道锁）。
 *
 * 2026-12-19 后端优化 A1 起，日志默认只保留 aiCallLogProjection 白名单里的元数据，
 * 不再依赖本清单拦正文——清单外的用途同样不采集。保留它是为了把既有口径锁死：
 * 这些 purpose 承载想法正文、健康摘要、图片与任务原话，任何开关都不能放开。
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
  // planning 的输入含已筛选情境——一律不落正文。
  'personal_context_extraction',
  'personal_context_verification',
  'personal_context_request',
  'personal_context_planning',
  // Matter 对账（2026-09-11 方案 §12.3）：请求含 Matter 快照与用户消息。
  'matter_reconciliation',
  // 任务分步推进（2026-09-25 实施规格 §11.4）：请求含任务正文/清单/障碍原话。
  'matter_execution_plan',
  // 截图识别（2026-09-09 方案 §5.1）与全能截图捕捉（2026-11-30）：请求含用户图片本体，
  // 识别完即弃，日志只留元数据（图片字节数/图型/置信度）。
  'vision_extraction',
  'vision_capture',
  'vision_line_items',
  // 目标共创（2026-09-17 完整开发计划任务 3）：请求含用户愿望原话与会话快照。
  'goal_workshop',
  // 「今天减负」当日安排整理（2026-10-03 方案 §11.6）：请求含任务标题/日程/用户表达。
  'today_relief_plan',
  // 想法语义关联（2026-09-10 方案 §16.2）：请求含用户想法正文与主题代表片段，响应含逐字证据。
  'thought_semantic_relate_v1',
  'thought_semantic_relate_v2',
  // 归档类别理解器（2026-10-12 主题双通道·零打扰）：请求携带成员笔记片段与移出反证。
  'thought_category_brief_v1',
  // 想法脉络核对（2026-11-16 想法方案 §6 C2）：请求含送审窗口正文，响应含双侧逐字证据。
  'thought_followup_v1',
  'thought_topic_name_v1',
  'thought_topic_summary_v1',
  // 想法按需洞察（2026-09-24 方案 §5.1）：请求含笔记原文，响应含观察/推测。
  'thought_insight_v1',
  // 云端分析四通道（2026-09-10 健康域入快照拍板）：快照/回放素材含健康摘要等敏感数据。
  'cloud_deep_analysis',
  'cloud_period_replay',
  'cloud_context_plan',
  'cloud_replay_digest',
  // 深度报告各子阶段专用路由（2026-12-19 A2）：writer / 修复 / 核验 / 档案指令化 / 领域路由，
  // 请求含报告问题与用户档案材料，响应含报告正文——同样不落正文。
  'cloud_deep_report_writer',
  'cloud_deep_report_repair',
  'cloud_deep_report_checker',
  'cloud_deep_report_profile',
  'cloud_deep_report_domain_router',
  // HoloAI「一个发现」两阶段（2026-10-23 实施包 03 §3.3）：请求含用户记录匿名材料。
  'discovery_candidate_v1',
  'discovery_verify_v1',
  'today_daily_brief',
];

export function createAdminLogStore(options = {}) {
  const maxEntries = positiveNumber(options.maxEntries, DEFAULT_MAX_ENTRIES);
  const maxDetailChars = positiveNumber(options.maxDetailChars, DEFAULT_MAX_DETAIL_CHARS);
  const retentionDays = positiveNumber(options.retentionDays, LOG_RETENTION_DAYS);
  const db = options.db ?? null;
  const runtimeEnvironment = options.runtimeEnvironment ?? process.env.NODE_ENV ?? "development";
  // 正文采集只服务于离线合成调试：必须「显式开启」且「非生产运行环境」同时成立。
  // 其余一切情况（缺省、false、生产误配）都走 aiCallLogProjection 的元数据路径。
  const captureContent = options.contentCaptureEnabled === true && runtimeEnvironment !== "production";
  const metadataOnlyPurposes = new Set(
    options.forceMetadataOnlyPurposes ?? DEFAULT_METADATA_ONLY_PURPOSES,
  );
  const now = options.now ?? (() => new Date());
  const counters = { dbWriteFailures: 0 };

  // 内存热缓存（最近 HOT_CACHE_SIZE 条，供管理后台与内部诊断快速读取）
  const hotCache = [];
  // 未完成调用的落库索引：长流式或高并发下条目可能先被挤出热缓存，
  // 完成时凭这里记的行号继续回写用量与结果，账目不丢。完成后即移除。
  const pending = new Map();

  // SQLite prepared statements（延迟初始化）
  let stmts = null;
  function getStmts() {
    if (stmts || !db) return stmts;
    stmts = {
      insertLog: db.prepare(`
        INSERT INTO ai_call_logs (device_id, call_type, purpose, provider, model, is_stream,
          prompt_type, prompt_version, request_summary, response_summary,
          redaction_applied, content_capture_enabled, asr_file_type, asr_result_length, session_id,
          candidate_count, schema_version)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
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
          replay_source = COALESCE(?, replay_source),
          stage_ms = ?,
          image_bytes = ?,
          content_chars = COALESCE(?, content_chars),
          reasoning_chars = COALESCE(?, reasoning_chars),
          tool_call_count = COALESCE(?, tool_call_count),
          quote_downgrades = COALESCE(?, quote_downgrades),
          missing_decision_downgrades = COALESCE(?, missing_decision_downgrades),
          vision_image_type = COALESCE(?, vision_image_type),
          vision_unrelated_category = COALESCE(?, vision_unrelated_category)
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
    };
    return stmts;
  }

  /** 响应里的阶段耗时（如截图识别的 stageMs）：只收固定键的非负整数毫秒，存成 JSON 文本。 */
  function stageMsJson(response) {
    const stageMs = response?.stageMs;
    if (!stageMs || typeof stageMs !== "object") return null;
    const cleaned = {};
    for (const name of STAGE_MS_KEYS) {
      const value = stageMs[name];
      if (Number.isSafeInteger(value) && value >= 0) cleaned[name] = value;
    }
    return Object.keys(cleaned).length > 0 ? JSON.stringify(cleaned) : null;
  }

  /** 本地合成调试模式下才保留正文；默认路径一律返回 false。 */
  function captureFor(purpose) {
    return captureContent && !metadataOnlyPurposes.has(purpose);
  }

  function startAiCall(input) {
    const callType = input.request?.asr ? 'asr' : 'chat';
    const id = randomUUID();
    // 语音不采集正文；其余用途在本地合成调试模式下才保留请求体。
    const capture = callType !== 'asr' && captureFor(input.purpose);
    const startedAt = now();
    // 任何缓存、序列化、写库之前先生成安全记录
    const request = capture ? truncateDeep(input.request, maxDetailChars) : projectRequestMeta(input.request);

    const entry = {
      id,
      type: callType === 'asr' ? 'asr.transcriptions' : 'ai.chat.completions',
      status: 'pending',
      startedAt: startedAt.toISOString(),
      finishedAt: null,
      durationMs: null,
      deviceId: input.deviceId,
      purpose: input.purpose ?? null,
      provider: input.provider ?? null,
      model: input.model ?? null,
      promptType: input.promptType ?? null,
      promptVersion: input.promptVersion ?? null,
      stream: input.stream === true,
      request,
      response: null,
      error: null,
      usage: null,
      replaySource: null,
      asrFileType: input.asrFileType ?? null,
      asrResultLength: null,
    };

    // 内存缓存
    hotCache.unshift(entry);
    if (hotCache.length > HOT_CACHE_SIZE) hotCache.length = HOT_CACHE_SIZE;
    // 未完成索引只服务于在途调用：长时间没有收尾的记录（进程内已不可能再完成）定期剔除，防止无限增长
    if (pending.size > PENDING_INDEX_SOFT_LIMIT) {
      const staleBefore = startedAt.getTime() - PENDING_MAX_AGE_MS;
      for (const [key, value] of pending) {
        if (value.startedAtMs < staleBefore) pending.delete(key);
      }
    }

    // SQLite 持久化
    const s = getStmts();
    if (s) {
      try {
        // 摘要列只在本机合成调试模式下写原文；其余情况留空——安全元数据只进热缓存，
        // 数据库里保留的是结构化列（用途、通道、耗时、用量、错误码、Prompt 版本）
        const requestSummary = capture
          ? truncateText(redactText(JSON.stringify(input.request)), CONTENT_CAPTURE_MAX_CHARS)
          : null;
        // 想法语义关联的候选规模与协议版本（迁移 #39）：白名单内的整数元数据，落独立列供聚合定位
        const safeMeta = capture ? null : projectRequestMeta(input.request);
        const result = s.insertLog.run(
          input.deviceId,
          callType,
          entry.purpose,
          entry.provider,
          entry.model,
          entry.stream ? 1 : 0,
          entry.promptType,
          entry.promptVersion,
          requestSummary,
          null, // response_summary — 调用完成后填充
          capture ? 1 : 0,
          capture ? 1 : 0,
          entry.asrFileType,
          null, // asr_result_length — 调用完成后填充
          // 会话关联键（2026-10-19 前后端链路打通）：与 product_events / request_logs 同列对齐
          input.sessionId ?? null,
          Number.isSafeInteger(safeMeta?.candidateCount) ? safeMeta.candidateCount : null,
          Number.isSafeInteger(safeMeta?.schemaVersion) ? safeMeta.schemaVersion : null,
        );
        entry._rowId = result.lastInsertRowid;
        pending.set(id, {
          rowId: result.lastInsertRowid,
          startedAtMs: startedAt.getTime(),
          purpose: entry.purpose,
        });
      } catch (err) {
        counters.dbWriteFailures += 1;
        console.error('[AdminLogStore] SQLite insert 失败:', describeError(err));
      }
    }

    return entry.id;
  }

  function finishAiCall(id, result) {
    const entry = hotCache.find((item) => item.id === id);
    const record = pending.get(id);
    // 既不在热缓存也没有未完成记录：迟到的重复完成，忽略
    if (!entry && !record) return;
    const rowId = entry ? entry._rowId : record.rowId;
    const purpose = entry ? entry.purpose : record.purpose;
    const startedAtMs = entry ? Date.parse(entry.startedAt) : record.startedAtMs;
    const capture = captureFor(purpose);
    const endedAt = now();
    const durationMs = endedAt.getTime() - startedAtMs;

    // 与 startAiCall 同一道闸门：先投影，再进缓存与数据库
    const response = capture
      ? truncateDeep(result.response, maxDetailChars)
      : projectResponseMeta(result.response);
    const error = capture
      ? truncateDeep(result.error, maxDetailChars)
      : projectErrorMeta(result.error);
    // token 用量独立落列（成本计量）：上游 usage 形状
    // { prompt_tokens, completion_tokens, prompt_tokens_details:{cached_tokens}, completion_tokens_details:{reasoning_tokens} }
    const usage = normalizeUsage(result.usage);
    const asrResultLength = result.asrResultLength ?? null;
    const replaySource = result.replaySource ?? null;
    pending.delete(id);

    if (entry) {
      entry.status = result.status;
      entry.finishedAt = endedAt.toISOString();
      entry.durationMs = durationMs;
      entry.response = response;
      entry.error = error;
      entry.replaySource = replaySource;
      if (asrResultLength != null) {
        entry.asrResultLength = asrResultLength;
      }
      // 多次完成（如校验失败后再次收尾）时沿用已落下的用量，不覆盖、不重复累加
      if (usage) entry.usage = {
        ...usage, ...entry.usage,
        ...Object.fromEntries(Object.entries(usage).filter(([, value]) => value != null)),
      };
    }

    // SQLite 更新
    const s = getStmts();
    if (s && rowId != null) {
      try {
        const responseSummary = capture && result.response
          ? truncateText(redactText(JSON.stringify(result.response)), CONTENT_CAPTURE_MAX_CHARS)
          : null;
        s.updateLog.run(
          durationMs,
          error ? JSON.stringify(error) : null,
          responseSummary,
          entry ? entry.asrResultLength : asrResultLength,
          usage?.promptTokens ?? null,
          usage?.completionTokens ?? null,
          usage?.cachedTokens ?? null,
          usage?.reasoningTokens ?? null,
          replaySource,
          stageMsJson(result.response),
          Number.isSafeInteger(result.response?.imageBytes) && result.response.imageBytes >= 0
            ? result.response.imageBytes
            : null,
          // 输出形态（迁移 44）：只记字数与次数，排查「思考字段有没有出现、有没有调工具」
          safeCount(response?.contentLength),
          safeCount(response?.reasoningLength),
          safeCount(response?.toolCallCount),
          // 想法语义关联单候选保守降级计数（迁移 45）：纯非负整数，metadata_only 下持久可观测
          safeCount(response?.quoteDowngrades),
          safeCount(response?.missingDecisionDowngrades),
          // 识图图型与无关图分类枚举（迁移 46）：经 projectResponseMeta 白名单投影的受控枚举，不含图片内容
          typeof response?.imageType === "string" ? response.imageType : null,
          typeof response?.unrelatedCategory === "string" ? response.unrelatedCategory : null,
          rowId
        );
      } catch (err) {
        counters.dbWriteFailures += 1;
        console.error('[AdminLogStore] SQLite update 失败:', describeError(err));
      }
    }
  }

  /** 历史摘要列的安全读取：解析失败（如旧行为截断后拼接说明）视为不可用，不抛出、不打印原文。 */
  function parseStored(text) {
    if (typeof text !== 'string') return { ok: true, value: null };
    try {
      return { ok: true, value: JSON.parse(text) };
    } catch {
      return { ok: false, value: null };
    }
  }

  function safeCount(value) {
    return Number.isSafeInteger(value) && value >= 0 ? value : null;
  }

  function storedErrorCode(error) {
    if (error == null) return null;
    if (typeof error !== 'object' || Array.isArray(error)) return LEGACY_ERROR_UNREADABLE;
    return projectErrorMeta(error).code;
  }

  /** 数据库行 → 详情。新旧记录都经同一份安全投影读出。 */
  function rowToDetail(row) {
    const request = parseStored(row.request_summary);
    const response = parseStored(row.response_summary);
    const error = parseStored(row.error_message);
    const detailUnavailable = !request.ok || !response.ok || !error.ok;
    const tokenUsage = normalizeUsage({
      prompt_tokens: row.prompt_tokens,
      completion_tokens: row.completion_tokens,
      prompt_tokens_details: { cached_tokens: row.cached_tokens },
      completion_tokens_details: { reasoning_tokens: row.reasoning_tokens },
    });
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
      promptType: row.prompt_type ?? null,
      promptVersion: row.prompt_version ?? null,
      stream: row.is_stream === 1,
      request: captureContent ? request.value : projectRequestMeta(request.value),
      response: captureContent ? response.value : projectResponseMeta({
        // 没开正文采集的行 response_summary 为空：输出形态从独立列读出。
        // 迁移 44 之前写入、或写入时开着正文采集的行，三列为空——此时保留摘要里自带的同名字段，不能用空值盖掉。
        ...(response.value && typeof response.value === 'object' && !Array.isArray(response.value) ? response.value : {}),
        ...(row.content_chars != null ? { contentLength: row.content_chars } : {}),
        ...(row.reasoning_chars != null ? { reasoningLength: row.reasoning_chars } : {}),
        ...(row.tool_call_count != null ? { toolCallCount: row.tool_call_count } : {}),
        ...(row.vision_image_type != null ? { imageType: row.vision_image_type } : {}),
        ...(row.vision_unrelated_category != null ? { unrelatedCategory: row.vision_unrelated_category } : {}),
      }),
      error: !error.ok
        ? { code: LEGACY_ERROR_UNREADABLE }
        : (error.value == null
          ? null
          : (captureContent ? error.value : projectErrorMeta(error.value, { legacy: true }))),
      usage: tokenUsage
        // 迁移 19 之前的旧行没有 token 列，用量只藏在响应摘要里
        ?? (response.ok ? normalizeUsage(response.value?.usage) : null),
      replaySource: row.replay_source ?? null,
      asrFileType: row.asr_file_type ?? null,
      asrResultLength: row.asr_result_length ?? null,
      // 阶段耗时与图片字节数（迁移 #42 起有值；旧行为 null）
      stageMs: parseStored(row.stage_ms).value,
      imageBytes: row.image_bytes ?? null,
      // 历史详情不可用：旧行为把超长正文截断后存成了不完整的 JSON，只保留时间/类型/耗时/用量
      ...(detailUnavailable ? { detailUnavailable: true } : {}),
    };
  }

  function toDetail(entry) {
    return {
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
      promptType: entry.promptType,
      promptVersion: entry.promptVersion,
      stream: entry.stream,
      request: entry.request,
      response: entry.response,
      error: entry.error,
      usage: entry.usage ?? null,
      replaySource: entry.replaySource,
      asrFileType: entry.asrFileType,
      asrResultLength: entry.asrResultLength,
    };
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
            const error = parseStored(row.error_message);
            results.push({
              id,
              type: row.call_type === 'asr' ? 'asr.transcriptions' : 'ai.chat.completions',
              // 没有结果也没有错误且缺耗时：调用开始后进程中断，如实显示 pending
              status: row.error_message ? 'error' : (row.duration_ms != null ? 'success' : 'pending'),
              startedAt: row.created_at,
              finishedAt: row.created_at,
              durationMs: row.duration_ms,
              deviceId: row.device_id,
              purpose: row.purpose,
              provider: row.provider,
              model: row.model,
              stream: row.is_stream === 1,
              errorCode: !error.ok
                ? LEGACY_ERROR_UNREADABLE
                : storedErrorCode(error.value),
              asrFileType: row.asr_file_type ?? null,
              asrResultLength: row.asr_result_length ?? null,
            });
          }
        }
      } catch (err) {
        counters.dbWriteFailures += 1;
        console.error('[AdminLogStore] SQLite list 失败:', describeError(err));
      }
    }

    return results;
  }

  function get(id) {
    // 先查热缓存
    const cached = hotCache.find((entry) => entry.id === id);
    if (cached) return toDetail(cached);

    // 再查 SQLite
    const s = getStmts();
    if (s) {
      try {
        const row = s.getLog.get(Number(id) || 0);
        if (!row) return null;
        return rowToDetail(row);
      } catch (err) {
        console.error('[AdminLogStore] SQLite get 失败:', describeError(err));
      }
    }

    return null;
  }

  /**
   * 清理过期日志，返回删除数。启动与周期清理由 app 的 logRetention 统一调度，
   * 这里保留入口供独立使用存储的调用方按需触发。
   */
  async function cleanup() {
    if (!db) return 0;
    try {
      return await deleteExpiredRows(db, { table: 'ai_call_logs', retentionDays });
    } catch (err) {
      console.error('[AdminLogStore] 清理过期日志失败:', describeError(err));
      return null;
    }
  }

  /** 运行指标（供业务监控读取）：热缓存大小、未完成调用数、落库失败次数。 */
  function stats() {
    return { hotCacheSize: hotCache.length, pending: pending.size, ...counters };
  }

  return {
    maxDetailChars,
    /** 调用方据此决定是否把 messages 交给日志组件：仅本机合成调试模式为 true。 */
    capturesContent: captureFor,
    startAiCall,
    finishAiCall,
    list,
    get,
    cleanup,
    stats,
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
