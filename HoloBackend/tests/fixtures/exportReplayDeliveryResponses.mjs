// 云端任务领取 / 回执生命周期的后端真实响应导出模块（A2 客户端验收，2026-12-19）。被两处调用：
//   scripts/export-replay-delivery-responses.mjs     生成 Swift 契约夹具
//   tests/replay-delivery-fixture-drift.test.js       防漂移
//
// 用 app.js 的真实装配（createApp 默认注入：预算包装层 + 真实供应商适配器 + 真实额度台账），
// 上游走桩 fetch（.invalid 域名），零外网连接；全部为合成数据。与 AI2 的
// tests/cloud-route-end-to-end.test.js 同一套搭建方式。维护者：AI3；云执行器归 AI2。
import { randomBytes } from "node:crypto";

import { createApp } from "../../src/app.js";
import { createDatabase } from "../../src/db/database.js";
import { loadConfig } from "../../src/config.js";
import { makeQuotaLedger, VALID_DIGEST } from "./cloudTaskTestKit.js";

const TEST_KEY = randomBytes(32).toString("base64");
const DEEPSEEK = { provider: "deepseek", model: "deepseek-flash", temperature: 0.2, maxTokens: 16384, reasoningEffort: "medium" };
const QWEN = { provider: "qwen", model: "qwen3.7-flash", temperature: 0.3, maxTokens: 4096, reasoningEffort: "low" };
export const VALID_REPLAY = JSON.stringify({
  title: "平稳的一周",
  summary: "这一周节奏平稳，记账和打卡都保持得不错。",
  cards: [{ id: "c1", type: "overview", title: "概览", body: "本周整体平稳。" }],
});
/// 上游错误正文里的标记：用于断言它不会出现在任何回给客户端的字段里
const UPSTREAM_BODY_MARKER = "SYNTH-UPSTREAM-BODY-MARKER";

function createWiredApp({ quotaAllowed = true, backgroundCost = undefined } = {}) {
  const database = createDatabase({ dbPath: ":memory:" });
  const ledger = makeQuotaLedger({ allowed: quotaAllowed });
  const app = createApp({
    database,
    auth: { enforceAppAttest: false },
    runtimeEnvironment: "test",
    cloudAnalysisEncryptionKey: TEST_KEY,
    aiCallLogs: { enabled: true },
    routes: {
      ...loadConfig().routes,
      agent_loop: { ...DEEPSEEK, requestLimits: { perMinute: 60, perDay: 500 } },
      insight: { ...QWEN, requestLimits: { perMinute: 10, perDay: 50 } },
      replayDigest: { ...QWEN, requestLimits: { perMinute: 10, perDay: 50 } },
      personal_context_planning: { ...QWEN, requestLimits: { perMinute: 10, perDay: 50 } },
    },
    providers: {
      deepseek: { type: "openai-compatible", baseURL: "https://deepseek.invalid/v1", apiKey: "test-key" },
      qwen: { type: "openai-compatible", baseURL: "https://qwen.invalid/v1", apiKey: "test-key" },
    },
    quotaActionLedgerStore: { ...ledger, reset() {} },
    ...(backgroundCost ? { backgroundCost } : {}),
  });
  return app;
}

async function withUpstream(responses, run) {
  const original = globalThis.fetch;
  globalThis.fetch = async () => {
    const next = responses.shift();
    if (next === undefined) throw new Error("UPSTREAM_EXHAUSTED");
    return next;
  };
  try {
    return await run();
  } finally {
    globalThis.fetch = original;
  }
}

const okCompletion = (content) => new Response(JSON.stringify({
  choices: [{ index: 0, message: { role: "assistant", content }, finish_reason: "stop" }],
  usage: { prompt_tokens: 120, completion_tokens: 30 },
}), { status: 200, headers: { "content-type": "application/json" } });
const upstreamBadRequest = () => new Response(JSON.stringify({ error: { message: UPSTREAM_BODY_MARKER, type: "invalid_request_error" } }),
  { status: 400, headers: { "content-type": "application/json" } });

async function record(steps, name, note, response, bodyText = null) {
  const body = bodyText ?? await response.text();
  steps.push({ name, note, status: response.status, body });
}

async function startTask(app, deviceId, taskType) {
  const response = await app.request("/v1/ai/agent/cloud/start", {
    method: "POST",
    headers: { "content-type": "application/json", "x-holo-device-id": deviceId },
    body: JSON.stringify({ question: taskType === "replay_digest" ? "replay_digest" : "本月", taskType }),
  });
  const bodyText = await response.text();   // 响应体只能读一次：先读出文本再取任务编号
  return { response, bodyText, taskId: JSON.parse(bodyText).taskId };
}

async function waitForTerminal(app, deviceId, taskId) {
  for (let attempt = 0; attempt < 400; attempt += 1) {
    const response = await app.request(`/v1/ai/agent/cloud/${taskId}`, { headers: { "x-holo-device-id": deviceId } });
    const body = await response.clone().json();
    if (body.status === "completed" || body.status === "failed") return response;
    await new Promise((resolve) => setTimeout(resolve, 10));
  }
  throw new Error("任务未在限定时间内到达终态");
}

export async function buildReplayDeliveryResponses() {
  const steps = [];
  const headersFor = (deviceId) => ({ "content-type": "application/json", "x-holo-device-id": deviceId });

  // —— 场景一：周期回放成功 → 回执 → 重复回执 → 回执后再领取 ——
  await withUpstream([okCompletion(VALID_REPLAY)], async () => {
    const app = createWiredApp();
    const deviceId = "device-replay-ok";
    const started = await startTask(app, deviceId, "period_replay");
    await record(steps, "replay_start", "发起：未上传快照前是 uploading", started.response, started.bodyText);
    const taskId = started.taskId;
    await record(steps, "replay_snapshot_uploaded", "上传快照后进入队列",
      await app.request(`/v1/ai/agent/cloud/${taskId}/snapshot`, {
        method: "PUT", headers: headersFor(deviceId),
        body: JSON.stringify({ periodType: "weekly", summary: "合成周期素材" }),
      }));
    await record(steps, "replay_completed_with_result", "生成完成、尚未回执：结果可领取",
      await waitForTerminal(app, deviceId, taskId));
    await record(steps, "replay_ack", "回执：服务端销毁结果副本",
      await app.request(`/v1/ai/agent/cloud/${taskId}/ack`, { method: "POST", headers: headersFor(deviceId) }));
    await record(steps, "replay_ack_repeated", "重复回执幂等",
      await app.request(`/v1/ai/agent/cloud/${taskId}/ack`, { method: "POST", headers: headersFor(deviceId) }));
    await record(steps, "replay_completed_after_ack", "回执后再领取：仍是 completed，但不再带 result",
      await app.request(`/v1/ai/agent/cloud/${taskId}`, { headers: headersFor(deviceId) }));
  });

  // —— 场景二：上游 400 → 失败，失败原因是受控文案 + 错误码，不含上游正文 ——
  await withUpstream([upstreamBadRequest()], async () => {
    const app = createWiredApp();
    const deviceId = "device-replay-upstream-400";
    const { taskId } = await startTask(app, deviceId, "period_replay");
    await app.request(`/v1/ai/agent/cloud/${taskId}/snapshot`, {
      method: "PUT", headers: headersFor(deviceId),
      body: JSON.stringify({ periodType: "weekly", summary: "合成周期素材" }),
    });
    await record(steps, "replay_failed_upstream_400", "上游确定性错误：只调一次、不重试",
      await waitForTerminal(app, deviceId, taskId));
  });

  // —— 场景三：额度不足 → 失败 ——
  await withUpstream([okCompletion(VALID_REPLAY)], async () => {
    const app = createWiredApp({ quotaAllowed: false });
    const deviceId = "device-replay-quota";
    const { taskId } = await startTask(app, deviceId, "period_replay");
    await app.request(`/v1/ai/agent/cloud/${taskId}/snapshot`, {
      method: "PUT", headers: headersFor(deviceId),
      body: JSON.stringify({ periodType: "weekly", summary: "合成周期素材" }),
    });
    await record(steps, "replay_failed_quota_exceeded", "会员额度不足：不外发到模型",
      await waitForTerminal(app, deviceId, taskId));
  });

  // —— 场景四：显式取消 → 之后再查是 404 ——
  await withUpstream([], async () => {
    const app = createWiredApp();
    const deviceId = "device-replay-cancel";
    const { taskId } = await startTask(app, deviceId, "period_replay");
    await app.request(`/v1/ai/agent/cloud/${taskId}/snapshot`, {
      method: "PUT", headers: headersFor(deviceId),
      body: JSON.stringify({ periodType: "weekly", summary: "合成周期素材" }),
    });
    await record(steps, "replay_cancel", "显式取消",
      await app.request(`/v1/ai/agent/cloud/${taskId}`, { method: "DELETE", headers: headersFor(deviceId) }));
    await record(steps, "replay_get_after_cancel", "取消后再领取：404",
      await app.request(`/v1/ai/agent/cloud/${taskId}`, { headers: headersFor(deviceId) }));
  });

  // —— 场景五：回放摘要（另一种结果信封）——
  await withUpstream([okCompletion(VALID_DIGEST)], async () => {
    const app = createWiredApp();
    const deviceId = "device-digest-ok";
    const started = await startTask(app, deviceId, "replay_digest");
    const taskId = started.taskId;
    await app.request(`/v1/ai/agent/cloud/${taskId}/snapshot`, {
      method: "PUT", headers: headersFor(deviceId),
      body: JSON.stringify({ oldDigest: "七月摘要", newReplay: { title: "八月回放" } }),
    });
    await record(steps, "digest_completed_with_result", "回放摘要信封：kind=replay_digest",
      await waitForTerminal(app, deviceId, taskId));
  });

  // —— 场景六：回放摘要不消耗用户回放额度 —— 会员额度台账拒绝时摘要任务照常完成（A2-05）——
  await withUpstream([okCompletion(VALID_DIGEST)], async () => {
    const app = createWiredApp({ quotaAllowed: false });
    const deviceId = "device-digest-quota";
    const { taskId } = await startTask(app, deviceId, "replay_digest");
    await app.request(`/v1/ai/agent/cloud/${taskId}/snapshot`, {
      method: "PUT", headers: headersFor(deviceId),
      body: JSON.stringify({ oldDigest: "七月摘要", newReplay: { title: "八月回放" } }),
    });
    await record(steps, "digest_completed_despite_quota_ledger_denied", "摘要任务不受会员回放额度台账约束",
      await waitForTerminal(app, deviceId, taskId));
  });

  // —— 场景七：后台成本预算用尽 —— 客户端 HoloReplayDigestService 靠失败原因里的
  // 「BACKGROUND_BUDGET_EXCEEDED」子串识别「预算墙：不回落直调，等额度恢复」；这条实测它是否仍成立 ——
  await withUpstream([okCompletion(VALID_DIGEST)], async () => {
    const app = createWiredApp({ backgroundCost: { dailyCNY: 0.000001, monthlyCNY: 0.000001, globalDailyCNY: 0.000001, globalMonthlyCNY: 0.000001 } });
    const deviceId = "device-digest-background-budget";
    const { taskId } = await startTask(app, deviceId, "replay_digest");
    await app.request(`/v1/ai/agent/cloud/${taskId}/snapshot`, {
      method: "PUT", headers: headersFor(deviceId),
      body: JSON.stringify({ oldDigest: "七月摘要", newReplay: { title: "八月回放" } }),
    });
    await record(steps, "digest_failed_background_budget", "回放摘要撞上后台成本预算墙",
      await waitForTerminal(app, deviceId, taskId));
  });

  return steps;
}

/// 每次运行都会变的值（任务编号、时间戳）归一为占位符，供防漂移比对形状与语义字段
export function normalizeReplayStep(step) {
  return {
    name: step.name, status: step.status,
    body: step.body
      .replace(/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/g, "<uuid>")
      .replace(/\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z/g, "<iso>")
      .replace(/("(expiresAt|stageUpdatedAt|startedAt|finishedAt)":\s*)\d{9,}/g, '$1<ms>'),
  };
}
