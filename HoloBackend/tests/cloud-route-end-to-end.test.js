// AI2 · A2 端到端接入验证（2026-12-19 后端优化执行包 A2「实际接入」）
//
// 前两个文件在执行器层证明了修复；本文件用 app.js 的真实装配（createApp 默认注入：
// 预算包装层 wrapProviders + 真实供应商适配器 + 真实日志落库 + 真实额度台账）走一遍
// 「创建任务 → 上传快照 → 自动执行 → 取件」，断言三件事在同一通道上：
//   真正收到请求的供应商 = ai_call_logs 落库的通道 = 任务配置的路由。
// 上游走桩 fetch（.invalid 域名），零外网连接；全部为合成数据。
import assert from "node:assert/strict";
import { test } from "node:test";
import { randomBytes } from "node:crypto";

import { createApp } from "../src/app.js";
import { createDatabase } from "../src/db/database.js";
import { loadConfig } from "../src/config.js";

const TEST_KEY = randomBytes(32).toString("base64");

const DEEPSEEK = { provider: "deepseek", model: "deepseek-flash", temperature: 0.2, maxTokens: 16384, reasoningEffort: "medium" };
const QWEN = { provider: "qwen", model: "qwen3.7-flash", temperature: 0.3, maxTokens: 4096, reasoningEffort: "low" };
const VALID_INSIGHT = JSON.stringify({
  title: "平稳的一周",
  summary: "这一周节奏平稳，记账和打卡都保持得不错。",
  cards: [{ id: "c1", type: "overview", title: "概览", body: "本周整体平稳。", evidence: [] }],
  suggestedQuestions: [],
});

const HEADERS = { "content-type": "application/json", "x-holo-device-id": "device-e2e" };

function createWiredApp() {
  const database = createDatabase({ dbPath: ":memory:" });
  const app = createApp({
    database,
    auth: { enforceAppAttest: false },
    runtimeEnvironment: "test",
    cloudAnalysisEncryptionKey: TEST_KEY,
    aiCallLogs: { enabled: true },
    // 与线上一致：深度分析走 DeepSeek，回放/摘要/规划走千问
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
  });
  return { app, db: database.db };
}

async function withUpstream(script, run) {
  const original = globalThis.fetch;
  const requests = {};
  globalThis.fetch = async (url, init) => {
    const vendor = new URL(String(url)).hostname.split(".")[0];
    (requests[vendor] ??= []).push(JSON.parse(init.body));
    const next = (script[vendor] ?? []).shift();
    if (next === undefined) throw new Error(`UPSTREAM_EXHAUSTED:${vendor}`);
    return next;
  };
  try {
    return await run(requests);
  } finally {
    globalThis.fetch = original;
  }
}

const okCompletion = (content) => new Response(JSON.stringify({
  choices: [{ index: 0, message: { role: "assistant", content }, finish_reason: "stop" }],
  usage: { prompt_tokens: 120, completion_tokens: 30 },
}), { status: 200, headers: { "content-type": "application/json" } });

async function submitReplay(app) {
  const start = await app.request("/v1/ai/agent/cloud/start", {
    method: "POST",
    headers: HEADERS,
    body: JSON.stringify({ question: "本月", taskType: "period_replay" }),
  });
  assert.equal(start.status, 200);
  const { taskId } = await start.json();
  const put = await app.request(`/v1/ai/agent/cloud/${taskId}/snapshot`, {
    method: "PUT",
    headers: HEADERS,
    body: JSON.stringify({ periodType: "weekly", summary: "合成周期素材" }),
  });
  assert.equal(put.status, 200);
  return taskId;
}

/** 上传后执行是异步触发的：轮询取件接口直到终态 */
async function waitForTerminal(app, taskId) {
  for (let i = 0; i < 200; i += 1) {
    const body = await (await app.request(`/v1/ai/agent/cloud/${taskId}`, { headers: HEADERS })).json();
    if (body.status === "completed" || body.status === "failed") return body;
    await new Promise((resolve) => setTimeout(resolve, 10));
  }
  throw new Error("任务未在限定时间内到达终态");
}

test("端到端：真实装配下回放请求发到千问通道，ai_call_logs 落库同一通道，额度台账提交 1 笔", async () => {
  const { app, db } = createWiredApp();

  await withUpstream({ qwen: [okCompletion(VALID_INSIGHT)] }, async (requests) => {
    const taskId = await submitReplay(app);
    const final = await waitForTerminal(app, taskId);

    assert.equal(final.status, "completed", JSON.stringify(final));
    assert.equal(final.result.kind, "period_replay");
    assert.equal(final.result.output, VALID_INSIGHT);

    // 真正收到请求的是 qwen；deepseek 零请求
    assert.equal(requests.qwen?.length, 1);
    assert.equal(requests.deepseek, undefined);
    assert.equal(requests.qwen[0].model, "qwen3.7-flash");

    // 落库的调用日志：一行 = 一次真实请求，通道/模型/用途与实际一致
    const logs = db.prepare("SELECT purpose, provider, model, error_message FROM ai_call_logs").all();
    assert.equal(logs.length, 1);
    assert.equal(logs[0].purpose, "cloud_period_replay");
    assert.equal(logs[0].provider, "qwen");
    assert.equal(logs[0].model, "qwen3.7-flash");
    assert.equal(logs[0].error_message, null);

    // 额度台账：按任务提交恰好 1 笔，无残留预留
    const ledger = db.prepare("SELECT action_id, status FROM quota_action_ledger").all();
    assert.deepEqual(ledger.map((row) => row.status), ["committed"]);
    assert.ok(ledger[0].action_id.includes(taskId));

    // 回执后结果不可再读；重复回执幂等
    assert.equal((await app.request(`/v1/ai/agent/cloud/${taskId}/ack`, { method: "POST", headers: HEADERS })).status, 200);
    const afterAck = await (await app.request(`/v1/ai/agent/cloud/${taskId}`, { headers: HEADERS })).json();
    assert.equal(afterAck.status, "completed");
    assert.equal(afterAck.result, undefined);
    assert.equal((await app.request(`/v1/ai/agent/cloud/${taskId}/ack`, { method: "POST", headers: HEADERS })).status, 200);
  });
});

test("端到端：上游 400（查无此模型）→ 只发 1 次、任务 failed、额度预留不残留、日志不含上游正文", async () => {
  const { app, db } = createWiredApp();

  await withUpstream({
    qwen: [new Response(JSON.stringify({ error: { message: "Model Not Exist SYNTH-UPSTREAM-BODY-MARKER" } }),
      { status: 400, headers: { "content-type": "application/json" } })],
  }, async (requests) => {
    const taskId = await submitReplay(app);
    const final = await waitForTerminal(app, taskId);

    assert.equal(final.status, "failed");
    assert.equal(requests.qwen?.length, 1, "确定性 400 只发 1 次（旧行为是 3 次 + 6 秒空等）");
    assert.equal(requests.deepseek, undefined);

    const logs = db.prepare("SELECT purpose, provider, model, error_message FROM ai_call_logs").all();
    assert.equal(logs.length, 1);
    assert.equal(logs[0].provider, "qwen");
    assert.equal(JSON.parse(logs[0].error_message).code, "MODEL_UNAVAILABLE");

    // 失败即释放预留：台账里不该有这笔动作
    assert.equal(db.prepare("SELECT COUNT(*) AS n FROM quota_action_ledger").get().n, 0);

    // 上游正文不进失败原因；用户拿到的是受控文案 + 错误码
    assert.ok(!String(final.failureReason).includes("SYNTH-UPSTREAM-BODY-MARKER"));
    assert.ok(String(final.failureReason).includes("MODEL_UNAVAILABLE"), final.failureReason);
  });
});

test("网络断开不等于用户取消：上传连接断开、轮询请求被中止，任务照常完成；只有显式 DELETE 才取消", async () => {
  const { app, db } = createWiredApp();

  await withUpstream({ qwen: [okCompletion(VALID_INSIGHT)] }, async () => {
    // 上传：请求已发出，客户端在拿到应答前就断开（切后台 / 断网 / 轮询超时都属于这一类）
    const { taskId } = await (await app.request("/v1/ai/agent/cloud/start", {
      method: "POST", headers: HEADERS, body: JSON.stringify({ question: "本月", taskType: "period_replay" }),
    })).json();
    const uploadAbort = new AbortController();
    await app.request(`/v1/ai/agent/cloud/${taskId}/snapshot`, {
      method: "PUT", headers: HEADERS, body: JSON.stringify({ periodType: "weekly" }), signal: uploadAbort.signal,
    });
    uploadAbort.abort();

    // 轮询请求带着「已中止」的信号：服务端不会因此取消任务（没拿到状态只是这一次轮询作废）
    const pollAbort = new AbortController();
    pollAbort.abort();
    await app.request(`/v1/ai/agent/cloud/${taskId}`, { headers: HEADERS, signal: pollAbort.signal }).catch(() => null);

    const final = await waitForTerminal(app, taskId);
    assert.equal(final.status, "completed", JSON.stringify(final));
    assert.equal(final.result.kind, "period_replay");
    const ledger = db.prepare("SELECT status FROM quota_action_ledger").all();
    assert.deepEqual(ledger, [{ status: "committed" }], "正常完成、正常扣一次");
    const outcomes = db.prepare("SELECT name FROM business_events WHERE name IN ('cancelled', 'failed', 'expired')").all();
    assert.deepEqual(outcomes, [], "没有任何失败或取消事件");

    // 对照：只有显式 DELETE 才取消
    const other = await (await app.request("/v1/ai/agent/cloud/start", {
      method: "POST", headers: HEADERS, body: JSON.stringify({ question: "本月", taskType: "period_replay" }),
    })).json();
    await app.request(`/v1/ai/agent/cloud/${other.taskId}/snapshot`, { method: "PUT", headers: HEADERS, body: JSON.stringify({ periodType: "weekly" }) });
    assert.equal((await app.request(`/v1/ai/agent/cloud/${other.taskId}`, { method: "DELETE", headers: HEADERS })).status, 200);
    assert.equal((await app.request(`/v1/ai/agent/cloud/${other.taskId}`, { headers: HEADERS })).status, 404);
  });
});

test("P2 回执处置只认首次销毁，旧版与未知值不推断落库", async () => {
  for (const outcome of ["persisted", "discarded", null, "other"]) {
    const { app, db } = createWiredApp();
    await withUpstream({ qwen: [okCompletion(VALID_INSIGHT)] }, async () => {
      const id = await submitReplay(app);
      assert.equal((await waitForTerminal(app, id)).status, "completed");
      for (const value of [outcome, outcome === "persisted" ? "discarded" : "persisted"]) {
        const headers = { ...HEADERS };
        if (value) headers["x-holo-result-outcome"] = value;
        const response = await app.request(`/v1/ai/agent/cloud/${id}/ack`, { method: "POST", headers });
        assert.deepEqual(await response.json(), { ok: true });
      }
      const afterAck = await app.request(`/v1/ai/agent/cloud/${id}`, { headers: HEADERS });
      assert.equal(afterAck.status, 200);
      assert.equal((await afterAck.json()).result, undefined);
      app.businessEvents.flush();
      const names = db.prepare("SELECT name FROM business_events WHERE name IN ('acknowledged','persisted','discarded') ORDER BY name").all().map(r => r.name);
      assert.deepEqual(names, ["acknowledged", ...(["persisted","discarded"].includes(outcome) ? [outcome] : [])]);
    });
  }
});
