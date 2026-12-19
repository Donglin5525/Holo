import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";

import { createAdminLogStore } from "../src/admin/adminLogStore.js";
import { createApp } from "../src/app.js";
import { createHoloSessionService } from "../src/auth/holoSession.js";
import { loadConfig } from "../src/config.js";
import { createDatabase } from "../src/db/database.js";
import { GatewayError } from "../src/errors.js";
import { createQuotaActionLedgerStore } from "../src/usage/quotaActionLedgerStore.js";

/**
 * A1 诊断日志最小化（2026-12-19 后端优化执行包 01 §A1.3）。
 *
 * 用随机合成标记证明：用户正文、工具参数/结果、模型输出、上游回显、伪凭证不会出现在
 * 任何诊断出口——热缓存详情、SQLite 原始列、控制台、管理后台列表/详情/页面、内部诊断接口。
 * 报告只输出命中数与位置分类，测试本身不打印任何标记。
 */

const ADMIN_TOKEN = "a1-admin-token";
const SESSION_SECRET = "a1-log-minimization-session-secret-1234567890";

/** 每次运行随机生成，标记之间互不包含。 */
function makeMarkers() {
  const make = (tag) => `SYNTH${tag}${randomUUID().replaceAll("-", "").slice(0, 12)}`;
  return {
    system: make("SYSTEM"),
    user: make("USER"),
    toolArg: make("TOOLARG"),
    toolResult: make("TOOLRES"),
    modelOut: make("MODELOUT"),
    upstream: make("UPSTREAM"),
    credential: make("CREDENTIAL"),
    nested: make("NESTED"),
  };
}

function markerHits(text, markers) {
  if (typeof text !== "string") return [];
  return Object.entries(markers)
    .filter(([, value]) => text.includes(value))
    .map(([name]) => name);
}

function makeProvider(markers, overrides = {}) {
  const calls = [];
  const usage = { prompt_tokens: 11, completion_tokens: 7, total_tokens: 18 };
  const answer = `${markers.modelOut} reply`;
  return {
    calls,
    passesThroughSSE: false,
    async complete(request) {
      calls.push(request);
      if (overrides.complete) return overrides.complete(request);
      return {
        id: "cmpl-synthetic",
        choices: [{ index: 0, message: { role: "assistant", content: answer }, finish_reason: "stop" }],
        usage,
      };
    },
    async *stream(request) {
      calls.push(request);
      if (overrides.stream) {
        yield* overrides.stream(request);
        return;
      }
      yield { choices: [{ index: 0, delta: { role: "assistant", content: answer }, finish_reason: null }] };
      yield { choices: [{ index: 0, delta: {}, finish_reason: "stop" }], usage };
    },
  };
}

function stubRoute(provider, extra = {}) {
  return {
    provider,
    model: "stub-model",
    temperature: 0.2,
    maxTokens: 256,
    requestLimits: { perMinute: 200, perDay: 2000 },
    ...extra,
  };
}

function recordingQuotaLedger(db) {
  const real = createQuotaActionLedgerStore(db);
  const calls = { reserve: [], commit: [], release: [] };
  return {
    calls,
    store: {
      reserve(input) {
        calls.reserve.push(input);
        return real.reserve(input);
      },
      commit(input) {
        calls.commit.push(input);
        return real.commit(input);
      },
      release(input) {
        calls.release.push(input);
        return real.release(input);
      },
    },
  };
}

function createHarness(markers, overrides = {}) {
  const database = createDatabase({ dbPath: ":memory:" });
  const quota = recordingQuotaLedger(database.db);
  const holoSessionService = createHoloSessionService({
    secret: SESSION_SECRET,
    internalSubjects: ["owner-sub"],
  });
  const app = createApp({
    database,
    auth: { enforceAppAttest: false },
    holoSessionService,
    appleIdentityVerifier: {
      async verify(token) {
        if (token === "owner-apple-token") return { sub: "owner-sub" };
        throw new Error("invalid Apple token");
      },
    },
    admin: { token: ADMIN_TOKEN },
    limits: { chatRequestsPerMinute: 200, chatRequestsPerDay: 2000 },
    quotaActionLedgerStore: quota.store,
    exposePromptEndpointsForTests: true,
    ...overrides,
  });
  return { app, db: database.db, quota };
}

async function postChat(app, body, headers = {}) {
  return app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: { "content-type": "application/json", "x-holo-device-id": "a1-synthetic-device", ...headers },
    body: JSON.stringify(body),
  });
}

async function ownerToken(app) {
  const response = await app.request("/v1/auth/apple/session", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ identityToken: "owner-apple-token" }),
  });
  return (await response.json()).token;
}

/** 控制台捕获：测试期间收走四个输出级别，结束后恢复。 */
async function captureConsole(run) {
  const lines = [];
  const levels = ["log", "info", "warn", "error"];
  const originals = Object.fromEntries(levels.map((level) => [level, console[level]]));
  for (const level of levels) {
    console[level] = (...args) => {
      lines.push(args.map((arg) => (typeof arg === "string" ? arg : JSON.stringify(arg))).join(" "));
    };
  }
  try {
    await run();
  } finally {
    for (const level of levels) console[level] = originals[level];
  }
  return lines.join("\n");
}

/**
 * 汇总一次 AI 调用之后的全部诊断出口。
 * 标记只要出现在任一出口即算泄漏。
 */
async function collectOutlets({ app, db, requestId, ownerAuthorization }) {
  const adminHeaders = { "x-holo-admin-token": ADMIN_TOKEN };
  const outlets = {};
  outlets["db:ai_call_logs"] = JSON.stringify(db.prepare("SELECT * FROM ai_call_logs").all());
  outlets["admin:list"] = await (await app.request("/v1/admin/logs", { headers: adminHeaders })).text();
  if (requestId) {
    outlets["admin:detail"] = await (
      await app.request(`/v1/admin/logs/${requestId}`, { headers: adminHeaders })
    ).text();
    if (ownerAuthorization) {
      outlets["internal:detail"] = await (
        await app.request(`/v1/internal/ai-logs/${requestId}`, {
          headers: { authorization: ownerAuthorization },
        })
      ).text();
    }
  }
  outlets["admin:page"] = await (await app.request("/admin/logs", { headers: adminHeaders })).text();
  return outlets;
}

function assertNoMarker(outlets, markers, context) {
  const hits = Object.entries(outlets)
    .map(([outlet, text]) => [outlet, markerHits(text, markers)])
    .filter(([, found]) => found.length > 0);
  assert.deepEqual(
    hits.map(([outlet, found]) => `${outlet}:${found.join(",")}`),
    [],
    `${context}：合成标记出现在诊断出口`,
  );
}

// ---------------------------------------------------------------------------
// A1-01 各业务路径的成功与失败
// ---------------------------------------------------------------------------

test("A1-01 非流式聊天成功：system/user 标记不进任何日志出口，业务响应仍含模型输出", async () => {
  const markers = makeMarkers();
  const provider = makeProvider(markers);
  const { app, db } = createHarness(markers, {
    routes: { chat: stubRoute("stub") },
    providerOverrides: [["stub", provider]],
  });
  const ownerAuthorization = `Bearer ${await ownerToken(app)}`;

  let response;
  const consoleText = await captureConsole(async () => {
    response = await postChat(app, {
      purpose: "chat",
      messages: [
        { role: "system", content: `规则：${markers.system}` },
        { role: "user", content: markers.user },
      ],
    });
  });

  assert.equal(response.status, 200);
  const payload = await response.json();
  // 标记确实进入了业务链路：模型侧收到 user 标记，响应里带回模型输出标记
  assert.ok(JSON.stringify(provider.calls[0].messages).includes(markers.user), "合成标记应到达模型侧");
  assert.ok(payload.choices[0].message.content.includes(markers.modelOut), "业务成功响应应保留模型输出");

  const outlets = await collectOutlets({
    app,
    db,
    requestId: response.headers.get("x-holo-request-id"),
    ownerAuthorization,
  });
  outlets["console"] = consoleText;
  assertNoMarker(outlets, markers, "非流式聊天成功");
});

test("A1-01 工具调用协议：工具参数与工具结果标记不进任何日志出口", async () => {
  const markers = makeMarkers();
  const provider = makeProvider(markers);
  const { app, db } = createHarness(markers, {
    routes: { chat_agent: stubRoute("stub") },
    providerOverrides: [["stub", provider]],
  });

  const response = await postChat(app, {
    purpose: "chat_agent",
    messages: [
      { role: "system", content: markers.system },
      { role: "user", content: markers.user },
      {
        role: "assistant",
        content: null,
        tool_calls: [{
          id: "call-synthetic",
          type: "function",
          function: { name: "create_task", arguments: JSON.stringify({ title: markers.toolArg }) },
        }],
      },
      { role: "tool", tool_call_id: "call-synthetic", content: `结果：${markers.toolResult}` },
      { role: "user", content: "继续" },
    ],
    tools: [{ type: "function", function: { name: "create_task", parameters: { type: "object" } } }],
  });

  assert.equal(response.status, 200);
  assert.ok(JSON.stringify(provider.calls[0].messages).includes(markers.toolResult), "工具结果标记应到达模型侧");

  const outlets = await collectOutlets({ app, db, requestId: response.headers.get("x-holo-request-id") });
  assertNoMarker(outlets, markers, "工具调用协议");
});

test("A1-01 上游失败：上游回显内容不进错误日志、管理详情与控制台（网关错误与未知异常）", async () => {
  const markers = makeMarkers();
  const failures = [
    () => new GatewayError("UPSTREAM_ERROR", `upstream rejected: ${markers.upstream}`, 502),
    () => new Error(`unexpected failure echoed ${markers.upstream}`),
  ];
  for (const fail of failures) {
    const provider = makeProvider(markers, {
      complete: () => {
        throw fail();
      },
    });
    const { app, db } = createHarness(markers, {
      routes: { chat: stubRoute("stub") },
      providerOverrides: [["stub", provider]],
    });
    const ownerAuthorization = `Bearer ${await ownerToken(app)}`;

    let response;
    const consoleText = await captureConsole(async () => {
      response = await postChat(app, {
        purpose: "chat",
        messages: [{ role: "user", content: markers.user }],
      });
    });
    assert.ok([500, 502].includes(response.status), `上游失败应返回 5xx，实际 ${response.status}`);

    const row = db.prepare("SELECT rowid AS id FROM ai_call_logs ORDER BY rowid DESC LIMIT 1").get();
    const outlets = await collectOutlets({ app, db, requestId: String(row.id), ownerAuthorization });
    outlets.console = consoleText;
    assertNoMarker(outlets, markers, "上游失败");
    // 错误诊断能力保留：受控错误码仍在
    const detail = await (await app.request(`/v1/admin/logs/${row.id}`, { headers: { "x-holo-admin-token": ADMIN_TOKEN } })).json();
    assert.equal(detail.log.error.code, "UPSTREAM_ERROR");
  }
});

test("A1-01 语音转写：转写全文不进日志，转写长度仍记录", async () => {
  const markers = makeMarkers();
  const { app, db } = createHarness(markers, {
    asrProvider: { async transcribe() { return { text: `转写内容 ${markers.user}` }; } },
  });

  const form = new FormData();
  form.append("audio", new Blob([new Uint8Array([1, 2, 3])], { type: "audio/m4a" }), "voice.m4a");
  form.append("durationSeconds", "3");
  const consoleText = await captureConsole(async () => {
    const response = await app.request("/v1/asr/transcriptions", {
      method: "POST",
      headers: { "x-holo-device-id": "a1-synthetic-device" },
      body: form,
    });
    assert.equal(response.status, 200);
    assert.ok((await response.json()).text.includes(markers.user), "业务响应应保留转写结果");
  });

  const outlets = await collectOutlets({ app, db });
  outlets.console = consoleText;
  assertNoMarker(outlets, markers, "语音转写");
  const row = db.prepare("SELECT asr_result_length FROM ai_call_logs WHERE purpose = 'asr_transcription'").get();
  assert.equal(row.asr_result_length, `转写内容 ${markers.user}`.length);
});

test("A1-01 后台测试聊天：测试内容只在直接返回的结果里，不进日志与页面", async () => {
  const markers = makeMarkers();
  const provider = makeProvider(markers);
  const { app, db } = createHarness(markers, {
    routes: { chat: stubRoute("stub") },
    providerOverrides: [["stub", provider]],
  });
  const headers = { "x-holo-admin-token": ADMIN_TOKEN };

  let response;
  const consoleText = await captureConsole(async () => {
    response = await app.request("/admin/test-chat", {
      method: "POST",
      headers: { ...headers, "content-type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({ purpose: "chat", message: markers.user }).toString(),
    });
  });
  assert.equal(response.status, 200, "测试聊天应直接返回结果页");
  const page = await response.text();
  assert.ok(page.includes(markers.modelOut), "结果页应展示模型输出");
  assert.ok(page.includes(markers.user), "结果页应展示本次测试输入");

  const outlets = await collectOutlets({ app, db });
  outlets.console = consoleText;
  assertNoMarker(outlets, markers, "后台测试聊天");
});

// ---------------------------------------------------------------------------
// A1-02 流式
// ---------------------------------------------------------------------------

test("A1-02 结构化流正常结束：日志只留用量与输出长度，不留正文", async () => {
  const markers = makeMarkers();
  const provider = makeProvider(markers);
  const headers = { "x-holo-admin-token": ADMIN_TOKEN };
  const { app, db, quota } = createHarness(markers, {
    routes: { chat: stubRoute("stub") },
    providerOverrides: [["stub", provider]],
  });

  const response = await postChat(app, {
    purpose: "chat",
    stream: true,
    messages: [{ role: "user", content: markers.user }],
  });
  assert.equal(response.status, 200);
  const sse = await response.text();
  assert.ok(sse.includes(markers.modelOut), "流式业务响应应保留模型输出");

  const requestId = response.headers.get("x-holo-request-id");
  const outlets = await collectOutlets({ app, db, requestId });
  assertNoMarker(outlets, markers, "结构化流正常结束");
  const detail = await (await app.request(`/v1/admin/logs/${requestId}`, { headers })).json();
  assert.equal(detail.log.response.text, undefined, "流式日志不应保留正文");
  assert.equal(detail.log.usage.completionTokens, 7, "流式 usage 只记一次");
  assert.equal(quota.calls.commit.length, 1, "成功只提交一次额度");
});

test("A1-02 SSE 透传流：不解析不积累正文，用量记一次", async () => {
  const markers = makeMarkers();
  const frames = [
    `data: ${JSON.stringify({ choices: [{ delta: { content: `${markers.modelOut} 甲` } }] })}\n\n`,
    `data: ${JSON.stringify({ choices: [{ delta: { content: "乙" }, finish_reason: "stop" }], usage: { prompt_tokens: 13, completion_tokens: 5, total_tokens: 18 } })}\n\n`,
    "data: [DONE]\n\n",
  ];
  const provider = makeProvider(markers, { stream: async function* () { yield* frames; } });
  provider.passesThroughSSE = true;
  const headers = { "x-holo-admin-token": ADMIN_TOKEN };
  const { app, db, quota } = createHarness(markers, {
    routes: { chat: stubRoute("stub") },
    providerOverrides: [["stub", provider]],
  });

  const response = await postChat(app, {
    purpose: "chat",
    stream: true,
    messages: [{ role: "user", content: markers.user }],
  });
  const sse = await response.text();
  assert.ok(sse.includes(markers.modelOut), "透传流业务响应应保留模型输出");

  const requestId = response.headers.get("x-holo-request-id");
  const outlets = await collectOutlets({ app, db, requestId });
  assertNoMarker(outlets, markers, "SSE 透传流");
  const detail = await (await app.request(`/v1/admin/logs/${requestId}`, { headers })).json();
  assert.equal(detail.log.usage.completionTokens, 5, "透传流 usage 只记一次");
  assert.equal(detail.log.response.finishReason, "stop", "结束原因仍可诊断");
  assert.equal(quota.calls.commit.length, 1, "成功只提交一次额度");
});

for (const scenario of ["首字前断开", "半途断开"]) {
  test(`A1-02 流式${scenario}：不积累正文，额度预留只释放一次`, async () => {
    const markers = makeMarkers();
    let openGate;
    const gate = new Promise((resolve) => { openGate = resolve; });
    let sawFirst = false;
    const provider = makeProvider(markers, {
      stream: async function* () {
        if (scenario === "半途断开") {
          yield { choices: [{ index: 0, delta: { content: `${markers.modelOut} 第一段` } }] };
          sawFirst = true;
        }
        await gate;
        yield { choices: [{ index: 0, delta: { content: `${markers.modelOut} 第二段` }, finish_reason: null }] };
      },
    });
    const { app, db, quota } = createHarness(markers, {
      routes: { chat: stubRoute("stub") },
      providerOverrides: [["stub", provider]],
    });

    const response = await postChat(app, {
      purpose: "chat",
      stream: true,
      messages: [{ role: "user", content: markers.user }],
    });
    assert.equal(response.status, 200);
    const reader = response.body.getReader();
    if (scenario === "半途断开") {
      await reader.read();
      assert.equal(sawFirst, true);
    }
    await reader.cancel();
    openGate();
    // 等待上游生成器恢复并走完成/失败收尾
    await new Promise((resolve) => setTimeout(resolve, 50));

    assert.equal(quota.calls.reserve.length, 1, "只预留一次");
    assert.equal(quota.calls.release.length, 1, `${scenario}：预留只释放一次`);
    assert.equal(quota.calls.commit.length, 0, `${scenario}：不应提交额度`);

    const rowId = db.prepare("SELECT rowid AS id FROM ai_call_logs ORDER BY rowid DESC LIMIT 1").get().id;
    const outlets = await collectOutlets({ app, db, requestId: String(rowId) });
    assertNoMarker(outlets, markers, `流式${scenario}`);
  });
}

// ---------------------------------------------------------------------------
// A1-03 开关与异常输入
// ---------------------------------------------------------------------------

test("A1-03 生产环境误设采集开关：标记既不落库也不进热缓存", () => {
  const markers = makeMarkers();
  const db = createDatabase({ dbPath: ":memory:" }).db;
  const store = createAdminLogStore({
    db,
    contentCaptureEnabled: true,
    runtimeEnvironment: "production",
  });
  const id = store.startAiCall({
    deviceId: "device-a1",
    purpose: "chat",
    provider: "stub",
    model: "stub-model",
    request: {
      messages: [
        { role: "system", content: markers.system },
        { role: "user", content: `${markers.user} api_key=${markers.credential}` },
      ],
    },
  });
  store.finishAiCall(id, {
    status: "success",
    response: { choices: [{ message: { role: "assistant", content: markers.modelOut } }] },
    usage: { prompt_tokens: 3, completion_tokens: 2 },
  });

  const row = db.prepare("SELECT * FROM ai_call_logs WHERE rowid = 1").get();
  assert.equal(row.content_capture_enabled, 0, "生产永不标记为已采集正文");
  assert.equal(row.request_summary, null, "生产不落请求摘要列");
  assert.equal(row.response_summary, null, "生产不落响应摘要列");
  assert.equal(markerHits(JSON.stringify(store.get(id)), markers).length, 0, "热缓存详情不含标记");
});

test("A1-03 未知用途默认只有元数据：新功能不自动获得采集权限", () => {
  const markers = makeMarkers();
  const db = createDatabase({ dbPath: ":memory:" }).db;
  const store = createAdminLogStore({ db });
  const id = store.startAiCall({
    deviceId: "device-a1",
    purpose: "brand_new_feature_v9",
    provider: "stub",
    model: "stub-model",
    request: {
      messages: [{ role: "user", content: markers.user }],
      nested: { deep: [{ value: markers.nested }] },
      authorization: `Bearer ${markers.credential}`,
    },
  });
  const detail = store.get(id);
  assert.equal(markerHits(JSON.stringify(detail), markers).length, 0, "未知用途只留元数据");
  // 正文虽不留，长度与条数仍可诊断
  assert.equal(detail.request.messageCount, 1);
  assert.equal(detail.request.messageRoles[0], "user");
  assert.equal(detail.request.contentLength, markers.user.length);
});

test("A1-03 恶意嵌套元数据：白名单键里的对象、超长值与非枚举角色被丢弃", () => {
  const markers = makeMarkers();
  const db = createDatabase({ dbPath: ":memory:" }).db;
  const store = createAdminLogStore({ db });
  const id = store.startAiCall({
    deviceId: "device-a1",
    purpose: "agent_loop",
    provider: "stub",
    model: "stub-model",
    request: {
      messageCount: { role: "user", content: markers.nested },
      messageRoles: ["user", { content: markers.nested }, markers.user],
      stage: `阶段 ${markers.nested}`,
      runId: { nested: markers.nested },
      contentLength: markers.user,
      responseFormat: { type: "json_object", schema: markers.nested },
      messages: [{ role: "user", content: markers.user }],
    },
  });
  const detail = store.get(id);
  assert.equal(markerHits(JSON.stringify(detail), markers).length, 0, "恶意元数据不得进入日志");
  assert.equal(detail.request.messageRoles[0], "user", "合法角色保留");
  assert.equal(detail.request.responseFormat, "json_object", "响应格式只留类型");
});

test("A1-03 缺少 usage：token 列保持 NULL，不伪造零费用", () => {
  const db = createDatabase({ dbPath: ":memory:" }).db;
  const store = createAdminLogStore({ db });
  const id = store.startAiCall({ deviceId: "device-a1", purpose: "chat", provider: "stub", model: "m" });
  store.finishAiCall(id, { status: "error", error: { code: "UPSTREAM_TIMEOUT" } });
  const row = db.prepare("SELECT prompt_tokens, completion_tokens FROM ai_call_logs WHERE rowid = 1").get();
  assert.equal(row.prompt_tokens, null);
  assert.equal(row.completion_tokens, null);
  assert.equal(store.get(id).usage ?? null, null);
});

test("A1-03 开关缺省与 false 等价：热缓存与数据库都不含正文", () => {
  const markers = makeMarkers();
  for (const flag of [undefined, false]) {
    const db = createDatabase({ dbPath: ":memory:" }).db;
    const store = createAdminLogStore({ db, ...(flag === undefined ? {} : { contentCaptureEnabled: flag }) });
    const id = store.startAiCall({
      deviceId: "device-a1",
      purpose: "chat",
      provider: "stub",
      model: "m",
      request: { messages: [{ role: "user", content: markers.user }], temperature: 0.2, maxTokens: 100 },
    });
    store.finishAiCall(id, { status: "success", response: { choices: [{ message: { content: markers.modelOut } }] } });
    assert.equal(markerHits(JSON.stringify(store.get(id)), markers).length, 0);
    assert.equal(markerHits(JSON.stringify(db.prepare("SELECT * FROM ai_call_logs").all()), markers).length, 0);
  }
});

// ---------------------------------------------------------------------------
// A1-04 历史行读时过滤
// ---------------------------------------------------------------------------

const LEGACY_ROWS = [
  {
    name: "采集开关开启时的完整请求",
    purpose: "chat",
    request_summary: JSON.stringify({
      messages: [
        { role: "system", content: "规则：__M_SYSTEM__" },
        { role: "user", content: "__M_USER__" },
      ],
      temperature: 0.3,
      maxTokens: 512,
    }),
    response_summary: JSON.stringify({
      choices: [{ message: { role: "assistant", content: "__M_MODELOUT__" }, finish_reason: "length" }],
      usage: { prompt_tokens: 20, completion_tokens: 9 },
    }),
    error_message: null,
    content_capture_enabled: 1,
    prompt_tokens: null,
    completion_tokens: null,
  },
  {
    name: "被截断的摘要",
    purpose: "insight",
    request_summary: `{"messages":[{"role":"user","content":"__M_USER__"}]\n...[truncated 49000 chars]`,
    // 模拟旧行为：超长正文被截断后拼接了说明后缀，JSON 不再完整
    response_summary: '{"choices":[{"message":{"content":"__M_MODELOUT__"\n...[truncated 49000 chars]',
    error_message: null,
    content_capture_enabled: 1,
  },
  {
    name: "带上游回显的错误",
    purpose: "agent_loop",
    request_summary: null,
    response_summary: null,
    error_message: JSON.stringify({ code: "MODEL_OUTPUT_INVALID", message: "模型输出与原文不符：__M_UPSTREAM__", status: 502 }),
    content_capture_enabled: 0,
    prompt_tokens: 77,
    completion_tokens: 31,
  },
  {
    name: "非 JSON 的错误文本",
    purpose: "chat",
    request_summary: null,
    response_summary: null,
    error_message: "Error: __M_UPSTREAM__ while calling upstream",
    content_capture_enabled: 0,
  },
];

function insertLegacyRows(db, markers) {
  const insert = db.prepare(`
    INSERT INTO ai_call_logs (device_id, call_type, purpose, provider, model, is_stream, request_summary,
      response_summary, redaction_applied, content_capture_enabled, error_message, duration_ms,
      prompt_tokens, completion_tokens, created_at)
    VALUES (?, 'chat', ?, 'deepseek', 'deepseek-flash', 0, ?, ?, 0, ?, ?, 1234, ?, ?,
      datetime('now', '-2 days'))
  `);
  return LEGACY_ROWS.map((row) => {
    const fill = (value) => typeof value === "string"
      ? value
        .replaceAll("__M_SYSTEM__", markers.system)
        .replaceAll("__M_USER__", markers.user)
        .replaceAll("__M_MODELOUT__", markers.modelOut)
        .replaceAll("__M_UPSTREAM__", markers.upstream)
      : value;
    const result = insert.run(
      "legacy-device",
      row.purpose,
      fill(row.request_summary),
      fill(row.response_summary),
      row.content_capture_enabled,
      fill(row.error_message),
      row.prompt_tokens ?? null,
      row.completion_tokens ?? null,
    );
    return { ...row, id: Number(result.lastInsertRowid) };
  });
}

test("A1-04 历史行：重建存储实例后，列表、详情与原始列读法都读不出旧格式里的标记", () => {
  const markers = makeMarkers();
  const db = createDatabase({ dbPath: ":memory:" }).db;
  const rows = insertLegacyRows(db, markers);
  // 热缓存为空，模拟进程重启后从 SQLite 读取
  const store = createAdminLogStore({ db });

  const outlets = {};
  outlets["legacy:list"] = JSON.stringify(store.list());
  for (const row of rows) {
    outlets[`legacy:detail#${row.id}`] = JSON.stringify(store.get(String(row.id)));
  }
  assertNoMarker(outlets, markers, "历史行读时过滤");

  // 可诊断的元数据保留：时间、用途、耗时、用量、受控错误码
  const detail = store.get(String(rows[0].id));
  assert.equal(detail.purpose, "chat");
  assert.equal(detail.durationMs, 1234);
  assert.equal(detail.startedAt != null, true);
  assert.equal(detail.response.finishReason, "length", "旧版原始响应仍可推出结束原因");
  assert.equal(detail.response.contentLength, markers.modelOut.length, "旧版原始响应只保留长度");
  // 迁移 19 之前的旧行没有 token 列，用量只藏在响应摘要里：读时还原为结构化用量
  assert.deepEqual(detail.usage, { promptTokens: 20, completionTokens: 9, cachedTokens: null, reasoningTokens: null });

  const truncated = store.get(String(rows[1].id));
  assert.equal(truncated.request, null, "截断 JSON 不返回原文");
  assert.equal(truncated.detailUnavailable, true, "截断详情显式标记为不可用");

  const withError = store.get(String(rows[2].id));
  assert.deepEqual(withError.error, { code: "MODEL_OUTPUT_INVALID", status: 502 }, "错误只留受控码与状态");
  assert.deepEqual(withError.usage, { promptTokens: 77, completionTokens: 31, cachedTokens: null, reasoningTokens: null });

  const textError = store.get(String(rows[3].id));
  assert.equal(textError.error.code, "LEGACY_ERROR_UNREADABLE", "非结构化旧错误不回显原文");

  const listed = store.list();
  assert.equal(listed.length, rows.length);
  assert.equal(listed.find((entry) => entry.id === String(rows[2].id)).errorCode, "MODEL_OUTPUT_INVALID");
  assert.equal(listed.find((entry) => entry.id === String(rows[3].id)).errorCode, "LEGACY_ERROR_UNREADABLE");
});

test("A1-04 历史行经管理后台与内部诊断接口读不出标记，其他请求仍可查", async () => {
  const markers = makeMarkers();
  const database = createDatabase({ dbPath: ":memory:" });
  insertLegacyRows(database.db, markers);
  const holoSessionService = createHoloSessionService({ secret: SESSION_SECRET, internalSubjects: ["owner-sub"] });
  const app = createApp({
    database,
    auth: { enforceAppAttest: false },
    holoSessionService,
    appleIdentityVerifier: { async verify() { return { sub: "owner-sub" }; } },
    admin: { token: ADMIN_TOKEN },
  });
  const token = await ownerToken(app);
  const headers = { "x-holo-admin-token": ADMIN_TOKEN };

  const outlets = {};
  outlets["admin:list"] = await (await app.request("/v1/admin/logs", { headers })).text();
  outlets["admin:page"] = await (await app.request("/admin/logs", { headers })).text();
  for (const row of database.db.prepare("SELECT id FROM ai_call_logs").all()) {
    outlets[`admin:detail#${row.id}`] = await (
      await app.request(`/v1/admin/logs/${row.id}`, { headers })
    ).text();
    outlets[`internal:detail#${row.id}`] = await (
      await app.request(`/v1/internal/ai-logs/${row.id}`, { headers: { authorization: `Bearer ${token}` } })
    ).text();
  }
  assertNoMarker(outlets, markers, "历史行经接口读取");

  // 其他请求仍可查：页面与列表正常返回
  const list = await (await app.request("/v1/admin/logs", { headers })).json();
  assert.equal(list.logs.length, LEGACY_ROWS.length);
  const page = await (await app.request("/admin/logs", { headers })).text();
  assert.match(page, /历史详情不可用/);
});

// ---------------------------------------------------------------------------
// A1-05 保留期清理
// ---------------------------------------------------------------------------

test("A1-05 保留期边界：仅过期行被清，临界值保留；可重复、可停止；失败可见且不影响主链路", async () => {
  const { createLogRetentionSweeper } = await import("../src/db/logRetention.js");
  const dir = mkdtempSync(join(tmpdir(), "holo-a1-retention-"));
  try {
    const database = createDatabase({ dbPath: join(dir, "logs.db") });
    const db = database.db;
    const insertRequest = db.prepare(
      "INSERT INTO request_logs (method, path, status_code, created_at) VALUES ('GET', '/v1/x', 200, ?)",
    );
    const insertCall = db.prepare(`
      INSERT INTO ai_call_logs (device_id, purpose, created_at) VALUES ('d', 'chat', ?)
    `);
    // 基准时刻 2026-12-19 04:00:00Z：请求日志保留 7 天，AI 日志保留 30 天
    const rows = {
      requestExpired: insertRequest.run("2026-12-12 03:59:59").lastInsertRowid,
      requestBoundary: insertRequest.run("2026-12-12 04:00:00").lastInsertRowid,
      requestFresh: insertRequest.run("2026-12-12 04:00:01").lastInsertRowid,
      callExpired: insertCall.run("2026-11-19 03:59:59").lastInsertRowid,
      callBoundary: insertCall.run("2026-11-19 04:00:00").lastInsertRowid,
      callFresh: insertCall.run("2026-11-19 04:00:01").lastInsertRowid,
    };

    let now = Date.parse("2026-12-19T04:00:00Z");
    const timers = [];
    const sweeper = createLogRetentionSweeper(db, {
      targets: [
        { table: "request_logs", retentionDays: 7 },
        { table: "ai_call_logs", retentionDays: 30 },
      ],
      intervalMs: 6 * 3600 * 1000,
      now: () => new Date(now),
      setTimer: (fn, ms) => {
        const handle = { fn, ms };
        timers.push(handle);
        return handle;
      },
      clearTimer: (handle) => {
        const index = timers.indexOf(handle);
        if (index >= 0) timers.splice(index, 1);
      },
    });

    const remaining = (table) => new Set(db.prepare(`SELECT id FROM ${table}`).all().map((row) => row.id));
    const report = await sweeper.runNow();
    assert.equal(report.deleted.request_logs, 1, "第一轮只清 1 条过期请求日志");
    assert.equal(report.deleted.ai_call_logs, 1, "第一轮只清 1 条过期 AI 日志");
    assert.deepEqual([...remaining("request_logs")].sort(), [rows.requestBoundary, rows.requestFresh].sort(), "临界值保留");
    assert.deepEqual([...remaining("ai_call_logs")].sort(), [rows.callBoundary, rows.callFresh].sort(), "临界值保留");

    // 时钟推进 1 秒再跑一轮：正好到期的边界行被清，未到期保留
    now += 1000;
    await sweeper.runNow();
    assert.deepEqual([...remaining("request_logs")], [rows.requestFresh]);
    assert.deepEqual([...remaining("ai_call_logs")], [rows.callFresh]);

    // 再跑一轮无变化（可重复）
    const third = await sweeper.runNow();
    assert.equal(third.deleted.request_logs + third.deleted.ai_call_logs, 0);

    // 周期清理：启动后注册一个定时器，停止后清掉且幂等
    sweeper.start();
    assert.equal(timers.length, 1);
    assert.equal(timers[0].ms, 6 * 3600 * 1000);
    sweeper.start();
    assert.equal(timers.length, 1, "重复启动不叠加定时器");
    sweeper.stop();
    sweeper.stop();
    assert.equal(timers.length, 0, "停止后无残留定时器");

    // 失败注入：目标表不存在 → 记失败、不抛出，另一张表照常清理
    const broken = createLogRetentionSweeper(db, {
      targets: [
        { table: "request_logs", retentionDays: 7 },
        { table: "table_does_not_exist", retentionDays: 7 },
      ],
      now: () => new Date(now),
    });
    const failedReport = await broken.runNow();
    assert.equal(failedReport.failures, 1, "失败被计数");
    assert.equal(failedReport.deleted.request_logs, 0, "前一个目标照常执行");
    const stats = broken.stats();
    assert.equal(stats.failures, 1);
    assert.ok(stats.lastError, "失败原因可见（只含名称与错误码）");

    // 主链路不受影响：清理失败后仍可正常写入请求日志
    insertRequest.run("2026-12-19 03:59:59");
    assert.equal(db.prepare("SELECT COUNT(*) AS n FROM request_logs").get().n, 2);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("A1-05 应用启动即带保留期清理句柄：停机关闭句柄后不再有定时器", async () => {
  const { app } = createHarness(makeMarkers());
  assert.equal(typeof app.logRetention?.runNow, "function", "应用应暴露保留期清理句柄");
  assert.equal(typeof app.logRetention?.stop, "function");
  assert.equal(typeof app.shutdown, "function", "应用应提供统一的关停汇总");
  const report = await app.logRetention.runNow();
  assert.equal(report.failures, 0);
  await app.shutdown();
  assert.equal(app.logRetention.stats().stopped, true);
});

// ---------------------------------------------------------------------------
// 请求日志与控制台
// ---------------------------------------------------------------------------

test("请求日志：动态路径归为路由模板，原始路径值不落库、不进控制台", async () => {
  const markers = makeMarkers();
  const { app, db } = createHarness(markers);
  let consoleText = "";
  consoleText = await captureConsole(async () => {
    const response = await app.request(`/v1/internal/ai-logs/${markers.nested}`, {
      headers: { authorization: `Bearer ${markers.credential}` },
    });
    assert.ok([401, 403].includes(response.status), `未授权应被拒绝，实际 ${response.status}`);
  });
  // 等批量写入落库（刷新间隔 2 秒）
  let row;
  for (let attempt = 0; attempt < 40 && !row; attempt += 1) {
    await new Promise((resolve) => setTimeout(resolve, 100));
    row = db.prepare("SELECT path FROM request_logs WHERE path LIKE '%ai-logs%' ORDER BY id DESC LIMIT 1").get();
  }
  assert.ok(row, "请求日志应落库");
  assert.equal(row.path, "/v1/internal/ai-logs/:requestId", "路径参数值归为路由模板");
  assert.equal(markerHits(consoleText, markers).length, 0, "控制台不输出路径参数值");
  assert.equal(markerHits(JSON.stringify(db.prepare("SELECT * FROM request_logs").all()), markers).length, 0);
});

test("控制台：非受控异常只输出名称与代码位置，不输出 message", async () => {
  const markers = makeMarkers();
  const { app } = createHarness(markers, {
    // 路由内未捕获的非受控异常：经统一错误处理出口输出到控制台
    contentReportStore: {
      list() {
        throw new Error(`boom ${markers.nested}`);
      },
    },
  });
  let response;
  const consoleText = await captureConsole(async () => {
    response = await app.request("/v1/admin/reports", { headers: { "x-holo-admin-token": ADMIN_TOKEN } });
  });
  assert.equal(response.status, 500);
  const body = await response.json();
  assert.equal(body.error.code, "INTERNAL_ERROR", "对外仍是受控错误协议");
  assert.equal(markerHits(JSON.stringify(body), markers).length, 0, "错误响应不回显异常原文");
  assert.equal(markerHits(consoleText, markers).length, 0, "控制台不得输出异常 message");
  assert.match(consoleText, /unexpected error Error/, "仍能看出是未预期错误");
});

// ---------------------------------------------------------------------------
// 用量完整性
// ---------------------------------------------------------------------------

test("热缓存被挤出的调用在完成时用量与错误仍落库，不丢账", () => {
  const db = createDatabase({ dbPath: ":memory:" }).db;
  const store = createAdminLogStore({ db });
  const ids = Array.from({ length: 60 }, () => store.startAiCall({
    deviceId: "device-a1",
    purpose: "chat",
    provider: "stub",
    model: "m",
    request: { messageCount: 1 },
  }));
  store.finishAiCall(ids[0], {
    status: "success",
    response: { choices: [{ message: { role: "assistant", content: "ok" } }] },
    usage: { prompt_tokens: 5, completion_tokens: 6 },
  });
  const row = db.prepare("SELECT prompt_tokens, completion_tokens, duration_ms FROM ai_call_logs WHERE rowid = 1").get();
  assert.deepEqual(row, { prompt_tokens: 5, completion_tokens: 6, duration_ms: row.duration_ms });
  assert.equal(typeof row.duration_ms, "number");
  // 被挤出的条目按数据库行号仍可读到用量（条目的随机 id 只存在于热缓存，属既有设计）
  assert.equal(store.get("1").usage.completionTokens, 6);
});

test("投影后的安全记录保留排障所需的元数据", () => {
  const db = createDatabase({ dbPath: ":memory:" }).db;
  const store = createAdminLogStore({ db });
  const id = store.startAiCall({
    deviceId: "device-a1",
    purpose: "chat",
    sessionId: "11111111-2222-3333-4444-555555555555",
    provider: "deepseek",
    model: "deepseek-flash",
    promptType: "system_prompt",
    promptVersion: 12,
    stream: false,
    request: {
      messageCount: 3,
      messageRoles: ["system", "user", "assistant"],
      contentLength: 420,
      responseFormat: { type: "json_object" },
      temperature: 0.3,
      maxTokens: 1024,
    },
  });
  store.finishAiCall(id, {
    status: "success",
    response: { choices: [{ message: { role: "assistant", content: "x".repeat(37) }, finish_reason: "length" }] },
    usage: { prompt_tokens: 100, completion_tokens: 50, prompt_tokens_details: { cached_tokens: 80 } },
    replaySource: null,
  });
  const detail = store.get(id);
  assert.deepEqual(detail.request, {
    messageCount: 3,
    messageRoles: ["system", "user", "assistant"],
    contentLength: 420,
    responseFormat: "json_object",
    temperature: 0.3,
    maxTokens: 1024,
  });
  assert.equal(detail.response.finishReason, "length");
  assert.equal(detail.response.contentLength, 37);
  assert.equal(detail.provider, "deepseek");
  assert.equal(detail.model, "deepseek-flash");
  assert.equal(detail.promptType, "system_prompt");
  assert.equal(detail.promptVersion, 12);
  assert.deepEqual(detail.usage, { promptTokens: 100, completionTokens: 50, cachedTokens: 80, reasoningTokens: null });
  // 重启后从数据库读到的关键字段一致
  const restarted = createAdminLogStore({ db }).get(String(db.prepare("SELECT id FROM ai_call_logs WHERE rowid = 1").get().id));
  assert.equal(restarted.id, String(db.prepare("SELECT id FROM ai_call_logs WHERE rowid = 1").get().id));
  assert.equal(restarted.usage.completionTokens, 50);
  assert.equal(restarted.promptVersion, 12);
});

test("配置：生产环境忽略误设的正文采集开关，非生产需显式的本地合成值", () => {
  const savedEnv = process.env.NODE_ENV;
  const savedCapture = process.env.HOLO_LOG_CAPTURE_CONTENT;
  const restore = (key, value) => {
    if (value === undefined) delete process.env[key];
    else process.env[key] = value;
  };
  try {
    process.env.NODE_ENV = "production";
    delete process.env.HOLO_LOG_CAPTURE_CONTENT;
    assert.equal(loadConfig().contentCaptureEnabled, false, "缺省不采集");
    process.env.HOLO_LOG_CAPTURE_CONTENT = "true";
    assert.equal(loadConfig().contentCaptureEnabled, false, "旧值 true 在任何环境都不再开启采集");
    process.env.HOLO_LOG_CAPTURE_CONTENT = "local-synthetic";
    assert.equal(loadConfig().contentCaptureEnabled, false, "生产即使写明本地合成值也不生效");
    process.env.NODE_ENV = "development";
    assert.equal(loadConfig().contentCaptureEnabled, true, "非生产 + 显式本地合成值才开启（仅用于离线合成调试）");
  } finally {
    restore("NODE_ENV", savedEnv);
    restore("HOLO_LOG_CAPTURE_CONTENT", savedCapture);
  }
});
