// AI2 云任务测试夹具（2026-12-19 后端优化执行包 A2）
// 多模拟供应商、可控时钟、记录型日志/额度、桩上游——供 cloud-route-dispatch 与
// cloud-call-reliability 两组测试共用。仅供测试使用，全部为合成样例，
// 不含任何真实用户内容、密钥或外网地址（桩上游一律走 .invalid 域名）。
import { randomBytes } from "node:crypto";

import { createDatabase } from "../../src/db/database.js";
import { createCloudAnalysisTaskStore } from "../../src/agent/cloudAnalysisTaskStore.js";
import { createCloudAnalysisExecutor } from "../../src/agent/cloudAnalysisExecutor.js";
import { createOpenAICompatibleProvider } from "../../src/providers/openAICompatibleProvider.js";
import { GatewayError } from "../../src/errors.js";

export const TEST_KEY = randomBytes(32).toString("base64");

// —— 路由夹具：与线上一致的组合（深度分析=deepseek/deepseek-flash，回放=qwen/qwen3.7-flash）——
export const DEEPSEEK_BASE = {
  provider: "deepseek", model: "deepseek-flash", temperature: 0.2, maxTokens: 16384, reasoningEffort: "medium",
};
export const QWEN_INSIGHT = {
  provider: "qwen", model: "qwen3.7-flash", temperature: 0.3, maxTokens: 4096, reasoningEffort: "low",
};

/** 合法洞察输出（title/summary 非空、cards 1~8 张）：period_replay 服务端校验的最小形态 */
export const VALID_INSIGHT = JSON.stringify({
  title: "平稳的一周",
  summary: "这一周节奏平稳，记账和打卡都保持得不错。",
  cards: [{ id: "c1", type: "overview", title: "概览", body: "本周整体平稳。", evidence: [] }],
  suggestedQuestions: [],
});
export const VALID_DIGEST = JSON.stringify({
  cumulativeDigest: "8月吃了5次麦当劳", coveredRangeStart: "2026-08-01", coveredRangeEnd: "2026-08-31",
  keyPatterns: [], trackedGoals: [],
});
export const VALID_PLAN = "本周计划：保持早睡，周三前完成报销。";

export function completion(content, usage = { prompt_tokens: 100, completion_tokens: 20 }) {
  return {
    choices: [{ index: 0, message: { role: "assistant", content }, finish_reason: "stop" }],
    usage,
  };
}

/**
 * 模拟供应商客户端：记录实际收到的请求。模型名不属于本厂商 → 直接判失败
 * （模拟上游「Model Not Exist」400）——即使本通道能编出合法 JSON 也不放行。
 */
export function makeVendor(vendor, responses = []) {
  const calls = [];
  return {
    calls,
    async complete(request) {
      calls.push(request);
      if (!String(request.model).startsWith(vendor)) {
        throw new GatewayError("MODEL_UNAVAILABLE", "Upstream returned 400", 503);
      }
      const next = responses.shift();
      if (next === undefined) throw new Error("PROVIDER_EXHAUSTED");
      return typeof next === "function" ? next(request) : completion(next);
    },
  };
}

/** 可控时钟：now 可推进；sleep 不真等，只记录退避时长 */
export function makeClock(startMs = Date.UTC(2026, 11, 19, 0, 0, 0)) {
  const waits = [];
  let current = startMs;
  return {
    waits,
    now: () => current,
    sleep: async (ms) => { waits.push(ms); current += ms; },
    advance: (ms) => { current += ms; },
  };
}

/** 记录型 AI 调用日志（与 adminLogStore 同接口）+ 控制台日志收集 */
export function makeLogRecorder() {
  const rows = [];
  const lines = [];
  const logger = {
    startAiCall(entry) {
      rows.push({ entry, finish: null });
      return rows.length;
    },
    finishAiCall(id, result) {
      rows[id - 1].finish = result;
    },
  };
  return { rows, lines, logger, push: (...args) => lines.push(args.map(String).join(" ")) };
}

export function makeQuotaLedger({ allowed = true } = {}) {
  const calls = { reserve: [], commit: 0, release: 0 };
  return {
    calls,
    reserve(input) {
      calls.reserve.push(input);
      return allowed
        ? {
            allowed: true, subjectId: "subj-1", tier: "free", quotaType: input.quotaType,
            actionId: "a", periodKey: "p", mode: input.mode,
          }
        : { allowed: false, reason: "quota_exceeded", userMessage: "本周洞察额度已用完" };
    },
    commit() { calls.commit += 1; },
    release() { calls.release += 1; },
  };
}

export const RESOLVER = { resolve: () => ({ usageSubjectId: "subj-1", tier: "free" }) };

/** 组装一个内存库 + 多供应商执行器；extras 覆盖任意执行器选项 */
export function makeHarness({ vendors, base = DEEPSEEK_BASE, startMs, extras = {} }) {
  const database = createDatabase({ dbPath: ":memory:" });
  const store = createCloudAnalysisTaskStore(database.db, { encryptionKey: TEST_KEY });
  const clock = makeClock(startMs);
  const log = makeLogRecorder();
  const quota = makeQuotaLedger();
  const pushes = [];
  const executor = createCloudAnalysisExecutor({
    taskStore: store,
    providers: new Map(Object.entries(vendors)),
    route: base,
    providerRetries: 3,
    clock,
    log: log.push,
    injectedQuestionTimeResolver: { resolveQuestionTime: async () => null },
    quotaLedger: quota,
    entitlementResolver: RESOLVER,
    pushNotifier: { notifyTaskCompleted: async (deviceId, payload) => pushes.push(payload) },
    aiCallLogger: log.logger,
    ...extras,
  });
  return { database, store, executor, clock, log, quota, pushes };
}

export function createReplayTask(store, { periodType = "weekly", snapshot, now, ttlMs, deviceId = "device-replay" } = {}) {
  const task = store.create({
    deviceId,
    question: "本月",
    taskType: "period_replay",
    ...(now != null ? { now } : {}),
    ...(ttlMs != null ? { ttlMs } : {}),
  });
  store.attachSnapshot({
    id: task.id,
    snapshot: snapshot ?? JSON.stringify({ periodType, summary: "合成周期素材" }),
  });
  return task;
}

export function createDigestTask(store, material = JSON.stringify({ oldDigest: "7月", newReplay: { title: "8月回放" } })) {
  const task = store.create({ deviceId: "device-digest", question: "replay_digest", taskType: "replay_digest" });
  store.attachSnapshot({ id: task.id, snapshot: material });
  return task;
}

export function createPlanTask(store, prompt = "帮我安排本周") {
  const task = store.create({ deviceId: "device-plan", question: "plan", taskType: "context_plan" });
  store.attachSnapshot({ id: task.id, snapshot: JSON.stringify({ prompt }) });
  return task;
}

// —— 真实适配器 + 桩 fetch：让「上游状态 → 错误分类 → 重试决策」整条链路走真实代码 ——

export const adapter = (vendor) => createOpenAICompatibleProvider({
  baseURL: `https://${vendor}.invalid/v1`,
  apiKey: "test-key",
});

/**
 * 按厂商分发的桩上游：每个厂商一条应答序列（Response 或返回 Response 的函数）；
 * 记录每个通道真正收到的请求体。桩函数替换全局 fetch，测试期间零外网连接。
 */
export async function withUpstream(script, run) {
  const original = globalThis.fetch;
  const requests = {};
  globalThis.fetch = async (url, init) => {
    const vendor = new URL(String(url)).hostname.split(".")[0];
    (requests[vendor] ??= []).push({
      url: String(url),
      body: JSON.parse(init.body),
      headers: init.headers,
      signal: init.signal,
    });
    const next = (script[vendor] ?? []).shift();
    if (next === undefined) throw new Error(`UPSTREAM_EXHAUSTED:${vendor}`);
    return typeof next === "function" ? next({ init }) : next;
  };
  try {
    return await run(requests);
  } finally {
    globalThis.fetch = original;
  }
}

export const httpResponse = (status, payload, headers = {}) => new Response(JSON.stringify(payload), {
  status,
  headers: { "content-type": "application/json", ...headers },
});
export const okCompletion = (content, usage) => httpResponse(200, completion(content, usage));
export const upstreamBusy = () => httpResponse(503, { error: { message: "busy" } });
export const upstreamDrop = () => { throw new TypeError("fetch failed"); };
