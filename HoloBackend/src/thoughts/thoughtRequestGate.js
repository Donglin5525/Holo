import { GatewayError } from "../errors.js";
import { validateBriefRequest, BRIEF_LIMITS } from "./categoryBriefSchema.js";
import {
  validateTopicNameRequest,
  validateTopicSummaryRequest,
  TOPIC_NAME_LIMITS,
  TOPIC_SUMMARY_LIMITS,
} from "./topicInsightSchema.js";
import { validateRelateRequest, RELATE_LIMITS } from "./semanticRelateSchema.js";
import { THOUGHT_REJECT_REASONS as R, rejectReasonOf, rejectFieldOf, THOUGHT_REQUEST_RULES_VERSION } from "./requestRules.js";
import { rateLimitMinuteReset, rateLimitDayReset } from "../usage/sqliteUsageStore.js";

/**
 * 想法三入口的请求准入守卫（2026-12-19 B2）。
 *
 * 一次请求在调用模型之前要过三道计数，此前它们混在一个桶里：
 *
 *   ① 非法上限（入口保护）  每设备每分钟**校验失败**的请求数（默认 10）。超过后返回 429。
 *   ② 入口总量（防滥用）    每设备每分钟**通过校验、将进入业务**的请求数。类别定义与语义关联
 *                          共用（同一隐私家族同一套闸门），上限沿用现有配置不变。
 *   ③ 业务次数（合法调用）  同 ② 的请求按用途再各记一桶，类别定义与语义关联分开，
 *                          默认上限 = ②，可单独收紧；总量仍被 ② 封顶，不是「两份可叠加的额度」。
 *
 * 顺序固定为 契约校验 →（失败：① → 400）→（通过：② → ③ → 放行）。
 *
 * 为什么校验在计数之前（2026-12-19 接入验收实锤后修正）：此前的实现是「先记总量、再校验」，
 * 坏请求在被判为坏之前就已经占了总量名额——所谓「非法上限」只是让第 11 个起的坏请求从 400
 * 变成 429，并没有替合法请求保住任何名额，20 个坏请求之后合法请求照样被挤成 429。
 * 现在校验失败只消耗 ①，永远到不了 ②③，也永远不会调用模型；合法请求的 ② 额度不被坏请求占用。
 * 代价是每个坏请求都会走一遍校验（请求体已按路由上限有界读取，校验是纯函数）。
 *
 * ② 沿用旧的计数桶名（thought_semantic_relate / thought_topic_name / thought_topic_summary），
 * 切换当天既有的分钟/日计数不清零；旧计数里含历史坏请求，所以当天合法请求的可用额度只会
 * 与切换前相同或更紧，不会出现「换桶即翻倍」。
 *
 * 隐私：守卫只记录受控原因枚举、字段路径模板和小整数计数，不接触也不保存任何用户内容。
 */

/** 每种请求的契约校验器、计数桶名与路由字节上限。 */
export const THOUGHT_REQUEST_KINDS = Object.freeze({
  category_brief: Object.freeze({
    validate: validateBriefRequest,
    ingressPurpose: "thought_semantic_relate",
    admittedPurpose: "thought_category_brief_admitted",
    maxBytes: BRIEF_LIMITS.requestBodyMaxBytes,
  }),
  semantic_relate: Object.freeze({
    validate: validateRelateRequest,
    ingressPurpose: "thought_semantic_relate",
    admittedPurpose: "thought_semantic_relate_admitted",
    maxBytes: RELATE_LIMITS.requestBodyMaxBytes,
  }),
  topic_name: Object.freeze({
    validate: validateTopicNameRequest,
    ingressPurpose: "thought_topic_name",
    admittedPurpose: "thought_topic_name_admitted",
    maxBytes: TOPIC_NAME_LIMITS.requestBodyMaxBytes,
  }),
  topic_summary: Object.freeze({
    validate: validateTopicSummaryRequest,
    ingressPurpose: "thought_topic_summary",
    admittedPurpose: "thought_topic_summary_admitted",
    maxBytes: TOPIC_SUMMARY_LIMITS.requestBodyMaxBytes,
  }),
});


/** 可选数量区间（日志用）：members 的规模分桶，只有枚举值。 */
const COUNT_BUCKETS = [[0, 2], [3, 4], [5, 10], [11, Infinity]];

// 窗口结束时间与限流存储共用同一实现（rateLimitMinuteReset / rateLimitDayReset）：
// 守卫按自己注入的时钟计算，保证与写入桶键的划分一致、且可被测试时钟复现。
const minuteWindowReset = (now) => rateLimitMinuteReset(now);
const dayWindowReset = (now) => rateLimitDayReset(now);

function bucketForCount(count) {
  const hit = COUNT_BUCKETS.find(([low, high]) => count >= low && count <= high);
  return hit ? `members:${hit[0]}-${Number.isFinite(hit[1]) ? hit[1] : "max"}` : "members:unknown";
}

/** 从 User-Agent 取构建号与平台（只有小整数和枚举，不记录 UA 原文）。 */
function describeUserAgent(userAgent) {
  const build = /\bHolo\/(\d+)\b/i.exec(userAgent ?? "");
  const platform = /Macintosh|HoloMac/i.test(userAgent ?? "") ? "mac"
    : /iPad/i.test(userAgent ?? "") ? "ipad"
      : /iPhone/i.test(userAgent ?? "") ? "ios" : "unknown";
  return { build: build ? Number(build[1]) : null, platform };
}

/** 构造 429：reason / scope / resetAt 都进 details，随 error 对象一起序列化到响应体。 */
function rateLimited(reason, extra) {
  return new GatewayError("RATE_LIMITED", "Device rate limit exceeded", 429, { reason, ...extra });
}

/**
 * 创建守卫。
 * usageStore: { consume({ deviceId, purpose, minuteLimit, dailyLimit }) → { allowed, reason?, resetAt? } }
 * onRejected(record): 每次拒绝回调一次（record 只含枚举与小整数），用于安全日志/指标。
 */
export function createThoughtRequestGate({ usageStore, now = () => Date.now(), onRejected = null }) {
  if (!usageStore || typeof usageStore.consume !== "function") {
    throw new Error("thoughtRequestGate requires a usageStore with consume()");
  }
  // 进程内聚合（只有枚举计数，重启清零），供只读指标与测试对账
  const rejectedTotals = new Map();

  function noteRejection(record) {
    const key = `${record.kind}|${record.status}|${record.reason}`;
    rejectedTotals.set(key, (rejectedTotals.get(key) ?? 0) + 1);
    if (onRejected) {
      try {
        onRejected(record);
      } catch {
        // 日志出口故障不能影响准入结论
      }
    }
  }

  /**
   * 准入一次请求。
   * 返回 { ok: true, parsed, schemaVersion } 或 { ok: false, error }；error 已带 code/status/details。
   * limits: { perMinute, perDay, invalidPerMinute?, admittedPerMinute? }
   */
  function admit({ kind, deviceId, body, limits, userAgent = null }) {
    const spec = THOUGHT_REQUEST_KINDS[kind];
    if (!spec) throw new Error(`Unknown thought request kind: ${kind}`);
    const at = now();
    const perMinute = Number(limits?.perMinute ?? 0);
    const perDay = Number(limits?.perDay ?? 0);
    const invalidPerMinute = Number(limits?.invalidPerMinute ?? Math.ceil(perMinute / 2));
    const admittedPerMinute = Number(limits?.admittedPerMinute ?? perMinute);
    const agent = describeUserAgent(userAgent);

    // 契约校验先行：失败只消耗非法上限，不进入口总量，也不进业务桶
    let parsed;
    try {
      parsed = spec.validate(body);
    } catch (error) {
      if (!(error instanceof GatewayError)) throw error;
      const reason = rejectReasonOf(error);
      const field = rejectFieldOf(error);
      if (invalidPerMinute > 0) {
        const invalid = usageStore.consume({
          deviceId, purpose: `${spec.ingressPurpose}_invalid`, minuteLimit: invalidPerMinute, dailyLimit: 0,
        });
        if (!invalid.allowed) {
          const limited = rateLimited("invalid_request_limit", { resetAt: minuteWindowReset(at) });
          noteRejection({ kind, schemaVersion: null, reason: "invalid_request_limit",
            field, status: 429, countBucket: null, ...agent });
          return { ok: false, error: limited };
        }
      }
      const countBucket = kind === "category_brief" && Array.isArray(body?.members)
        ? bucketForCount(body.members.length) : null;
      noteRejection({ kind, schemaVersion: typeof body?.schemaVersion === "number" ? body.schemaVersion : null,
        reason, field, status: error.status ?? 400, countBucket, ...agent });
      return { ok: false, error };
    }

    // ② 入口总量：只计通过校验的请求。perMinute <= 0 视为不限。
    if (perMinute > 0 || perDay > 0) {
      const ingress = usageStore.consume({
        deviceId, purpose: spec.ingressPurpose, minuteLimit: perMinute, dailyLimit: perDay,
      });
      if (!ingress.allowed) {
        const daily = ingress.reason === "daily_limit";
        const error = rateLimited(daily ? "daily_limit" : "minute_limit", {
          resetAt: daily ? dayWindowReset(at) : minuteWindowReset(at),
        });
        noteRejection({ kind, schemaVersion: parsed.schemaVersion, reason: daily ? "daily_limit" : "minute_limit",
          field: null, status: 429, countBucket: null, ...agent });
        return { ok: false, error };
      }
    }

    // ③ 业务次数：按用途分桶
    if (admittedPerMinute > 0) {
      const admitted = usageStore.consume({
        deviceId, purpose: spec.admittedPurpose, minuteLimit: admittedPerMinute, dailyLimit: 0,
      });
      if (!admitted.allowed) {
        const error = rateLimited("minute_limit", { scope: kind, resetAt: minuteWindowReset(at) });
        noteRejection({ kind, schemaVersion: parsed.schemaVersion, reason: "admitted_minute_limit",
          field: null, status: 429, countBucket: null, ...agent });
        return { ok: false, error };
      }
    }

    return { ok: true, parsed, schemaVersion: parsed.schemaVersion };
  }

  return {
    admit,
    /** 只读聚合快照：键为 kind|status|reason，值为累计次数（不含任何用户标识）。 */
    snapshot: () => Object.fromEntries([...rejectedTotals].sort(([a], [b]) => a.localeCompare(b))),
  };
}

// ────────────────────────── 请求体有界读取 ──────────────────────────

/**
 * 有界读取请求体：Content-Length 头超过上限直接拒绝；否则流式读取，累计字节一超过上限立即中止，
 * 不再把超大请求体整个读进内存。缺 Content-Length（分块传输）同样受字节上限约束。
 * 返回 { text, byteLength }。超限 413 INPUT_TOO_LARGE，UTF-8 非法 400 INVALID_JSON。
 */
export async function readBoundedBody(rawRequest, maxBytes) {
  const declared = Number(rawRequest.headers?.get?.("content-length") ?? 0);
  if (declared > maxBytes) {
    throw new GatewayError("INPUT_TOO_LARGE", `Request body exceeds ${maxBytes} bytes`, 413);
  }
  if (!rawRequest.body) return { text: "", byteLength: 0 };
  const reader = rawRequest.body.getReader();
  const chunks = [];
  let byteLength = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    byteLength += value.byteLength;
    if (byteLength > maxBytes) {
      await reader.cancel().catch(() => {});
      throw new GatewayError("INPUT_TOO_LARGE", `Request body exceeds ${maxBytes} bytes`, 413);
    }
    chunks.push(value);
  }
  const bytes = new Uint8Array(byteLength);
  let offset = 0;
  for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.byteLength; }
  let text;
  try {
    text = new TextDecoder("utf-8", { fatal: true }).decode(bytes);
  } catch {
    throw new GatewayError("INVALID_JSON", "Request body must be valid UTF-8", 400);
  }
  return { text, byteLength };
}

function parseJsonText(text) {
  try {
    return JSON.parse(text);
  } catch {
    throw new GatewayError("INVALID_JSON", "Request body must be valid JSON", 400);
  }
}

/**
 * 后台入口中间件用：有界读取 + 解析 JSON，并把结果同时放回两处——
 *   ① Hono 变量 `holoRequestBody`（{ body, byteLength }）：想法路由经 readThoughtRequestBody 复用真实字节数；
 *   ② Hono 的请求体缓存（bodyCache.json / bodyCache.text）：入口中间件下面还有自己调
 *      `context.req.json()` / `text()` 的路由（「一个发现」、想法整理等），回填后它们零改动、拿到同一份请求体。
 *
 * ② 不能省（2026-12-19 AI1 接线实测）：原始请求流只能读一次，不回填会让下游所有自行读请求体的路由
 * 拿不到 body（73 个用例失败）。也不能改用「读请求体副本」——副本是原始流的分叉，超限取消副本时
 * 要等另一份分叉被读完，而原始那份此刻无人读，会永久挂起。
 * 超限错误码沿用 BACKGROUND_INPUT_TOO_LARGE。
 */
export async function readBoundedJsonRequest(context, maxBytes) {
  let text;
  let byteLength;
  try {
    ({ text, byteLength } = await readBoundedBody(context.req.raw, maxBytes));
  } catch (error) {
    if (error?.code === "INPUT_TOO_LARGE") {
      throw new GatewayError("BACKGROUND_INPUT_TOO_LARGE", "Background context exceeds limit", 413);
    }
    throw error;
  }
  const body = parseJsonText(text);
  context.set?.("holoRequestBody", { body, byteLength });
  if (context.req?.bodyCache) {
    context.req.bodyCache.json = Promise.resolve(body);
    context.req.bodyCache.text = Promise.resolve(text);
  }
  return body;
}

/**
 * 想法路由用：按路由自己的上限取请求体。三种来路都覆盖：
 *   - 入口中间件已做过有界读取：复用真实字节数（精确）；
 *   - 原始流已被别人读过但没留下字节数：退回框架缓存，按重新序列化后的字节数检查（近似，宁严勿松）；
 *   - 没人读过：现读（路由未被中间件覆盖时仍受字节上限约束）。
 */
export async function readThoughtRequestBody(context, maxBytes) {
  const preRead = context.get?.("holoRequestBody");
  if (preRead) {
    assertRouteLimit(preRead.byteLength, maxBytes);
    return preRead.body;
  }
  if (context.req.raw.body?.locked) {
    let body;
    try {
      body = await context.req.json();
    } catch {
      throw new GatewayError("INVALID_JSON", "Request body must be valid JSON", 400);
    }
    assertRouteLimit(Buffer.byteLength(JSON.stringify(body) ?? ""), maxBytes);
    return body;
  }
  const { text, byteLength } = await readBoundedBody(context.req.raw, maxBytes);
  if (byteLength === 0) {
    throw new GatewayError("INVALID_JSON", "Request body must be valid JSON", 400);
  }
  return parseJsonText(text);
}

function assertRouteLimit(byteLength, maxBytes) {
  if (byteLength > maxBytes) {
    throw new GatewayError("INPUT_TOO_LARGE", `Request body exceeds ${maxBytes} bytes`, 413);
  }
}


/** 限流类拒绝的原因（封闭枚举，进响应体的 reason 与日志的 reason）。 */
export const GATE_LIMIT_REASONS = Object.freeze({
  invalidBurst: "invalid_request_limit",   // 非法请求超过每分钟上限
  ingressMinute: "minute_limit",           // 入口总量：分钟
  ingressDaily: "daily_limit",             // 入口总量：日
  admittedMinute: "admitted_minute_limit", // 业务桶（响应体另带 scope）
});
