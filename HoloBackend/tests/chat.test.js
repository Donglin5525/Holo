import assert from "node:assert/strict";
import { test } from "node:test";
import { randomUUID } from "node:crypto";

import { createApp } from "../src/app.js";
import { loadConfig } from "../src/config.js";
import { createDatabase } from "../src/db/database.js";
import { renderAdminLogsPage } from "../src/admin/adminLogsPage.js";

// 每个测试使用独立的内存数据库
function createTestDatabase() {
  return createDatabase({ dbPath: `:memory:` });
}

// agent_loop 走免费档 deepAnalysis 2/天，会先于限流拦截；限流类测试用 Plus 覆盖消除额度干扰
let lastTestDatabase;
function grantPlus(deviceId) {
  lastTestDatabase.db
    .prepare(
      `INSERT INTO subscription_acceptance_overrides (device_id, tier, updated_at)
       VALUES (?, 'plus', CURRENT_TIMESTAMP)`,
    )
    .run(deviceId);
}

function createTestApp(overrides = {}) {
  const database = overrides.database ?? createTestDatabase();
  lastTestDatabase = database;
  const app = createApp({
    database,
    auth: { enforceAppAttest: false },
    limits: {
      chatRequestsPerMinute: 2,
      chatRequestsPerDay: 10,
    },
    routes: {
      chat: {
        provider: "mock",
        model: "holo-mock",
        temperature: 0.2,
        maxTokens: 512,
      },
    },
    exposePromptEndpointsForTests: true,
    ...overrides,
  });
  return app;
}

function createRecordingAdminLogStore() {
  const entries = [];
  return {
    maxDetailChars: 20_000,
    entries,
    startAiCall(input) {
      const id = randomUUID();
      entries.push({
        id,
        ...input,
        status: "pending",
      });
      return id;
    },
    finishAiCall(id, result) {
      const entry = entries.find((item) => item.id === id);
      if (entry) {
        Object.assign(entry, result);
      }
    },
    list() {
      return entries;
    },
    get(id) {
      return entries.find((entry) => entry.id === id) ?? null;
    },
    cleanup() {},
  };
}

test("GET /v1/health returns gateway status", async () => {
  const app = createTestApp();

  const response = await app.request("/v1/health");

  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), {
    ok: true,
    service: "holo-ai-gateway",
  });
});

test("POST /v1/ai/chat/completions returns non-streaming model response", async () => {
  const app = createTestApp();

  const response = await app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-holo-device-id": "device-a",
    },
    body: JSON.stringify({
      purpose: "chat",
      stream: false,
      messages: [{ role: "user", content: "你好" }],
    }),
  });

  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), {
    id: "mock-chat-completion",
    provider: "mock",
    model: "holo-mock",
    choices: [
      {
        index: 0,
        message: {
          role: "assistant",
          content: "Mock response for: 你好",
        },
        finish_reason: "stop",
      },
    ],
  });
});

test("intent route reserves enough output tokens for verbose multi-action JSON", () => {
  const config = loadConfig();

  assert.ok(
    config.routes.intent.maxTokens >= 4096,
    `intent maxTokens should support multi-action JSON, got ${config.routes.intent.maxTokens}`,
  );
});

test("flexible query planner route reserves a dedicated structured output budget", () => {
  const config = loadConfig();

  assert.ok(
    config.routes.flexible_query_planner.maxTokens >= 4096,
    `flexible query planner maxTokens should be >= 4096, got ${config.routes.flexible_query_planner.maxTokens}`,
  );
  assert.equal(config.routes.flexible_query_planner.temperature, 0);
});

test("insight route reserves enough output tokens for reasoning models", () => {
  assert.ok(loadConfig().routes.insight.maxTokens >= 4096);
});

test("insight retries one empty response and returns the second valid result", async () => {
  let callCount = 0;
  const provider = {
    async complete(request) {
      callCount += 1;
      assert.equal(request.responseFormat, undefined, "insight 不应强制 json_object");
      return callCount === 1
        ? completion("", "stop")
        : completion('{"title":"上周","summary":"摘要","cards":[{"id":"c1","type":"overview","title":"概览","body":"本周平稳"}],"suggestedQuestions":[]}', "stop");
    },
  };
  const app = createTestApp({
    routes: {
      insight: { provider: "sequence", model: "reasoning-model", temperature: 0.3, maxTokens: 4096 },
    },
    providerOverrides: new Map([["sequence", provider]]),
  });

  const response = await sendInsight(app, "insight-empty-retry");
  assert.equal(response.status, 200);
  assert.equal(callCount, 2);
  assert.match((await response.json()).choices[0].message.content, /"title"/);
});

test("insight returns EMPTY_MODEL_RESPONSE after two empty responses", async () => {
  const provider = { async complete() { return completion("   ", "stop"); } };
  const app = createTestApp({
    routes: {
      insight: { provider: "sequence", model: "reasoning-model", temperature: 0.3, maxTokens: 4096 },
    },
    providerOverrides: new Map([["sequence", provider]]),
  });

  const response = await sendInsight(app, "insight-empty-terminal");
  assert.equal(response.status, 502);
  assert.equal((await response.json()).error.code, "EMPTY_MODEL_RESPONSE");
});

test("insight returns TRUNCATED_MODEL_RESPONSE when retry is still truncated", async () => {
  const provider = { async complete() { return completion('{"title":"incomplete"', "length"); } };
  const app = createTestApp({
    routes: {
      insight: { provider: "sequence", model: "reasoning-model", temperature: 0.3, maxTokens: 4096 },
    },
    providerOverrides: new Map([["sequence", provider]]),
  });

  const response = await sendInsight(app, "insight-truncated-terminal");
  assert.equal(response.status, 502);
  assert.equal((await response.json()).error.code, "TRUNCATED_MODEL_RESPONSE");
});

function completion(content, finishReason) {
  return {
    id: "test-insight",
    choices: [{
      index: 0,
      message: { role: "assistant", content },
      finish_reason: finishReason,
    }],
  };
}

function sendInsight(app, deviceId) {
  return app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: { "content-type": "application/json", "x-holo-device-id": deviceId },
    body: JSON.stringify({
      purpose: "insight",
      stream: false,
      messages: [{ role: "user", content: "{}" }],
    }),
  });
}

test("POST /v1/ai/chat/completions accepts flexible_query_planner purpose", async () => {
  const app = createTestApp();

  const response = await app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-holo-device-id": "flexible-query-planner-device",
    },
    body: JSON.stringify({
      purpose: "flexible_query_planner",
      stream: false,
      response_format: { type: "json_object" },
      messages: [{ role: "user", content: "输出一个查询计划" }],
    }),
  });

  assert.equal(response.status, 200);
});

test("intent mock routes category-specific spending amount queries to flexible_data_query", async () => {
  const app = createTestApp();

  const promptResponse = await app.request("/v1/prompts/intent_recognition");
  assert.equal(promptResponse.status, 200);
  const prompt = await promptResponse.json();

  const response = await app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-holo-device-id": "intent-fireworks-device",
    },
    body: JSON.stringify({
      purpose: "intent",
      stream: false,
      response_format: { type: "json_object" },
      messages: [
        { role: "system", content: prompt.content },
        { role: "user", content: "今年买烟花了多少钱" },
      ],
    }),
  });

  assert.equal(response.status, 200);
  const json = await response.json();
  const content = json.choices[0].message.content;
  const parsed = JSON.parse(content);
  assert.equal(parsed.mode, "query");
  assert.equal(parsed.items[0].intent, "flexible_data_query");
  assert.notEqual(parsed.items[0].intent, "query_analysis");
  assert.equal(parsed.items[0].extractedData.queryDomain, "finance");
  assert.match(parsed.items[0].extractedData.rawConstraints, /今年/);
  assert.match(parsed.items[0].extractedData.rawConstraints, /烟花/);
});

test("intent mock routes merchant count total and per-meal average to flexible_data_query", async () => {
  const app = createTestApp();

  const promptResponse = await app.request("/v1/prompts/intent_recognition");
  assert.equal(promptResponse.status, 200);
  const prompt = await promptResponse.json();

  const response = await app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-holo-device-id": "intent-merchant-average-device",
    },
    body: JSON.stringify({
      purpose: "intent",
      stream: false,
      response_format: { type: "json_object" },
      messages: [
        { role: "system", content: prompt.content },
        { role: "user", content: "最近一个月吃了多少吨麦当劳，花了多少钱，平均一顿多少钱" },
      ],
    }),
  });

  assert.equal(response.status, 200);
  const parsed = JSON.parse((await response.json()).choices[0].message.content);
  assert.equal(parsed.mode, "query");
  assert.equal(parsed.items[0].intent, "flexible_data_query");
  assert.notEqual(parsed.items[0].intent, "query_analysis");
  assert.match(parsed.items[0].extractedData.queryGoal, /次数/);
  assert.match(parsed.items[0].extractedData.queryGoal, /总额/);
  assert.match(parsed.items[0].extractedData.queryGoal, /平均每顿/);
  assert.match(parsed.items[0].extractedData.rawConstraints, /最近一个月/);
  assert.match(parsed.items[0].extractedData.rawConstraints, /麦当劳/);
});

test("intent mock routes direct income total queries to flexible_data_query", async () => {
  const app = createTestApp();

  const promptResponse = await app.request("/v1/prompts/intent_recognition");
  assert.equal(promptResponse.status, 200);
  const prompt = await promptResponse.json();

  const response = await app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-holo-device-id": "intent-income-total-device",
    },
    body: JSON.stringify({
      purpose: "intent",
      stream: false,
      response_format: { type: "json_object" },
      messages: [
        { role: "system", content: prompt.content },
        { role: "user", content: "今年的收入是多少" },
      ],
    }),
  });

  assert.equal(response.status, 200);
  const json = await response.json();
  const parsed = JSON.parse(json.choices[0].message.content);
  assert.equal(parsed.mode, "query");
  assert.equal(parsed.items[0].intent, "flexible_data_query");
  assert.equal(parsed.items[0].extractedData.queryDomain, "finance");
  assert.match(parsed.items[0].extractedData.rawConstraints, /今年/);
  assert.match(parsed.items[0].extractedData.rawConstraints, /收入/);
});

test("intent mock routes sleep and health status questions to health query_analysis", async () => {
  const app = createTestApp();

  const promptResponse = await app.request("/v1/prompts/intent_recognition");
  assert.equal(promptResponse.status, 200);
  const prompt = await promptResponse.json();

  const response = await app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-holo-device-id": "intent-sleep-health-device",
    },
    body: JSON.stringify({
      purpose: "intent",
      stream: false,
      response_format: { type: "json_object" },
      messages: [
        { role: "system", content: prompt.content },
        { role: "user", content: "最近状态不好，看看睡眠咋样" },
      ],
    }),
  });

  assert.equal(response.status, 200);
  const json = await response.json();
  const parsed = JSON.parse(json.choices[0].message.content);
  assert.equal(parsed.mode, "query");
  assert.equal(parsed.items[0].intent, "query_analysis");
  assert.equal(parsed.items[0].extractedData.analysisDomain, "health");
  assert.equal(parsed.items[0].extractedData.subDomain, "sleep");
  assert.equal(parsed.items[0].extractedData.periodLabel, "最近");
  assert.notEqual(parsed.items[0].intent, "query_habits");
});

test("personal state queries bypass the model and stay deterministic across repeated requests", async () => {
  let providerCallCount = 0;
  const failingProvider = {
    async complete() {
      providerCallCount += 1;
      throw new Error("明确的个人状态查询不应调用模型");
    },
  };
  const app = createTestApp({
    routes: {
      intent: {
        provider: "must-not-call",
        model: "unstable-intent-model",
        temperature: 1,
        maxTokens: 4096,
      },
    },
    providerOverrides: new Map([["must-not-call", failingProvider]]),
  });
  const cases = [
    "我最近状态怎么样",
    "我最近状态怎么样",
    "我最近状态如何",
    "帮我看看我近期的整体情况",
    "我最近财务和健康状态怎么样",
  ];

  for (const [index, input] of cases.entries()) {
    const response = await app.request("/v1/ai/chat/completions", {
      method: "POST",
      headers: {
        "content-type": "application/json",
        "x-holo-device-id": `deterministic-personal-state-${index}`,
      },
      body: JSON.stringify({
        purpose: "intent",
        stream: false,
        response_format: { type: "json_object" },
        messages: [{ role: "user", content: input }],
      }),
    });

    assert.equal(response.status, 200, input);
    const json = await response.json();
    assert.equal(json.id, "holo-deterministic-intent", input);
    const parsed = JSON.parse(json.choices[0].message.content);
    assert.equal(parsed.mode, "query", input);
    assert.equal(parsed.items[0].intent, "query_analysis", input);
    assert.equal(parsed.needsClarification, false, input);
  }

  assert.equal(providerCallCount, 0);
});

test("admin logs are disabled when HOLO_ADMIN_TOKEN is not configured", async () => {
  const app = createTestApp();

  const response = await app.request("/v1/admin/logs");

  assert.equal(response.status, 404);
  assert.equal((await response.json()).error.code, "ADMIN_DISABLED");
});

test("AI call logs can be captured independently from admin auth", async () => {
  const adminLogStore = createRecordingAdminLogStore();
  const app = createTestApp({ adminLogStore });

  const response = await app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-holo-device-id": "capture-without-admin",
    },
    body: JSON.stringify({
      purpose: "chat",
      stream: false,
      messages: [{ role: "user", content: "记录这次请求" }],
    }),
  });

  assert.equal(response.status, 200);
  assert.equal(adminLogStore.entries.length, 1);
  assert.equal(adminLogStore.entries[0].deviceId, "capture-without-admin");
  assert.equal(adminLogStore.entries[0].status, "success");
});

test("admin logs page displays UTC timestamps as UTC+8 local time", () => {
  const html = renderAdminLogsPage({
    token: "",
    logs: [
      {
        id: "1",
        type: "ai.chat.completions",
        status: "success",
        startedAt: "2026-05-16 09:32:11",
        durationMs: 120,
        purpose: "chat",
        provider: "mock",
        model: "holo-mock",
        deviceId: "device-a",
        stream: false,
      },
    ],
  });

  assert.match(html, /2026-05-16 17:32:11/);
});

test("admin logs reject missing or invalid tokens", async () => {
  const app = createTestApp({
    admin: {
      token: "test-admin-token",
    },
  });

  const missing = await app.request("/v1/admin/logs");
  assert.equal(missing.status, 401);

  const invalid = await app.request("/v1/admin/logs", {
    headers: {
      "x-holo-admin-token": "wrong-token",
    },
  });
  assert.equal(invalid.status, 401);
});

test("admin logs page redirects to login when password auth is enabled", async () => {
  const app = createTestApp({
    admin: {
      username: "admin",
      password: "test-password",
      sessionSecret: "test-session-secret",
    },
  });

  const response = await app.request("/admin/logs");

  assert.equal(response.status, 302);
  assert.equal(response.headers.get("location"), "/admin/login");
});

test("admin login sets a session cookie that can access logs and JSON details", async () => {
  const app = createTestApp({
    admin: {
      username: "admin",
      password: "test-password",
      sessionSecret: "test-session-secret",
    },
  });

  const loginResponse = await app.request("/admin/login", {
    method: "POST",
    headers: {
      "content-type": "application/x-www-form-urlencoded",
    },
    body: new URLSearchParams({
      username: "admin",
      password: "test-password",
    }).toString(),
  });

  assert.equal(loginResponse.status, 302);
  assert.equal(loginResponse.headers.get("location"), "/admin/logs");
  const cookie = loginResponse.headers.get("set-cookie");
  assert.match(cookie, /holo_admin_session=/);
  assert.match(cookie, /HttpOnly/);
  assert.match(cookie, /SameSite=Strict/);

  const chatResponse = await app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-holo-device-id": "cookie-admin-device",
    },
    body: JSON.stringify({
      purpose: "chat",
      stream: false,
      messages: [{ role: "user", content: "咖啡20" }],
    }),
  });
  assert.equal(chatResponse.status, 200);

  const logsPage = await app.request("/admin/logs", {
    headers: {
      cookie,
    },
  });
  assert.equal(logsPage.status, 200);

  const logsResponse = await app.request("/v1/admin/logs", {
    headers: {
      cookie,
    },
  });
  assert.equal(logsResponse.status, 200);
  const { logs } = await logsResponse.json();
  assert.equal(logs.length, 1);

  const detailResponse = await app.request(`/v1/admin/logs/${logs[0].id}`, {
    headers: {
      cookie,
    },
  });
  assert.equal(detailResponse.status, 200);
  const detail = await detailResponse.json();
  // 2026-12-19 后端优化 A1：管理后台详情只含元数据，不再回显消息正文
  assert.equal(detail.log.request.messages, undefined);
  assert.deepEqual(detail.log.request.messageRoles, ["system", "user"]);
  assert.equal(JSON.stringify(detail.log).includes("咖啡20"), false, "管理详情不含用户正文");
});

test("admin test chat form returns the result directly and keeps logs metadata-only", async () => {
  const app = createTestApp({
    admin: {
      username: "admin",
      password: "test-password",
      sessionSecret: "test-session-secret",
    },
  });

  const loginResponse = await app.request("/admin/login", {
    method: "POST",
    headers: {
      "content-type": "application/x-www-form-urlencoded",
    },
    body: new URLSearchParams({
      username: "admin",
      password: "test-password",
    }).toString(),
  });
  const cookie = loginResponse.headers.get("set-cookie");

  const testResponse = await app.request("/admin/test-chat", {
    method: "POST",
    headers: {
      "content-type": "application/x-www-form-urlencoded",
      cookie,
    },
    body: new URLSearchParams({
      purpose: "chat",
      message: "后台测试：早餐18",
    }).toString(),
  });
  assert.equal(testResponse.status, 200, "测试聊天直接返回结果页（2026-12-19 A1）");
  const resultPage = await testResponse.text();
  assert.match(resultPage, /测试调用结果/);
  assert.match(resultPage, /后台测试：早餐18/);
  assert.match(resultPage, /Mock response for: 后台测试：早餐18/);

  const pageResponse = await app.request("/admin/logs", {
    headers: {
      cookie,
    },
  });
  assert.equal(pageResponse.status, 200);
  const html = await pageResponse.text();
  assert.match(html, /测试 AI 调用/);
  // 日志页面只留元数据：测试输入与模型输出都不再出现在日志里
  assert.doesNotMatch(html, /后台测试：早餐18/);
  assert.doesNotMatch(html, /Mock response for: 后台测试：早餐18/);
  assert.match(html, /admin-console/);
});

test("admin prompt editor saves prompts and affects prompt API", async () => {
  const app = createTestApp({
    admin: {
      username: "admin",
      password: "test-password",
      sessionSecret: "test-session-secret",
    },
  });

  const loginResponse = await app.request("/admin/login", {
    method: "POST",
    headers: {
      "content-type": "application/x-www-form-urlencoded",
    },
    body: new URLSearchParams({
      username: "admin",
      password: "test-password",
    }).toString(),
  });
  const cookie = loginResponse.headers.get("set-cookie");

  const listResponse = await app.request("/admin/prompts", {
    headers: { cookie },
  });
  assert.equal(listResponse.status, 200);
  assert.match(await listResponse.text(), /intent_recognition/);

  const saveResponse = await app.request("/admin/prompts/system_prompt", {
    method: "POST",
    headers: {
      "content-type": "application/x-www-form-urlencoded",
      cookie,
    },
    body: new URLSearchParams({
      content: "测试 Prompt 内容",
    }).toString(),
  });
  assert.equal(saveResponse.status, 302);
  assert.equal(saveResponse.headers.get("location"), "/admin/prompts/system_prompt?notice=prompt_saved");

  const promptResponse = await app.request("/v1/prompts/system_prompt");
  assert.equal(promptResponse.status, 200);
  const prompt = await promptResponse.json();
  assert.equal(prompt.content, "测试 Prompt 内容");
  assert.equal(prompt.source, "managed");

  const resetResponse = await app.request("/admin/prompts/system_prompt", {
    method: "POST",
    headers: {
      "content-type": "application/x-www-form-urlencoded",
      cookie,
    },
    body: new URLSearchParams({
      action: "reset",
    }).toString(),
  });
  assert.equal(resetResponse.status, 302);
  assert.equal(resetResponse.headers.get("location"), "/admin/prompts/system_prompt?notice=prompt_reset");
});

test("admin login rejects invalid credentials without setting a session cookie", async () => {
  const app = createTestApp({
    admin: {
      username: "admin",
      password: "test-password",
      sessionSecret: "test-session-secret",
    },
  });

  const response = await app.request("/admin/login", {
    method: "POST",
    headers: {
      "content-type": "application/x-www-form-urlencoded",
    },
    body: new URLSearchParams({
      username: "admin",
      password: "wrong-password",
    }).toString(),
  });

  assert.equal(response.status, 401);
  assert.equal(response.headers.get("set-cookie"), null);
  assert.match(await response.text(), /账号或密码不正确/);
});

test("admin logs record non-streaming AI request and response metadata without content", async () => {
  const app = createTestApp({
    admin: {
      token: "test-admin-token",
    },
  });

  const chatResponse = await app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-holo-device-id": "admin-log-device",
    },
    body: JSON.stringify({
      purpose: "chat",
      stream: false,
      messages: [
        { role: "system", content: "你是 HoloAI" },
        { role: "user", content: "午饭35" },
      ],
    }),
  });
  assert.equal(chatResponse.status, 200);

  const logsResponse = await app.request("/v1/admin/logs", {
    headers: {
      "x-holo-admin-token": "test-admin-token",
    },
  });
  assert.equal(logsResponse.status, 200);

  const { logs } = await logsResponse.json();
  assert.equal(logs.length, 1);
  assert.equal(logs[0].status, "success");
  assert.equal(logs[0].purpose, "chat");
  assert.equal(logs[0].model, "holo-mock");

  const detailResponse = await app.request(`/v1/admin/logs/${logs[0].id}`, {
    headers: {
      "x-holo-admin-token": "test-admin-token",
    },
  });
  assert.equal(detailResponse.status, 200);
  const { log } = await detailResponse.json();
  // 2026-12-19 后端优化 A1：详情只含安全元数据——角色序列、长度、结束原因、用量；正文一律不保留
  assert.equal(log.request.messages, undefined);
  assert.deepEqual(log.request.messageRoles, ["system", "system", "user"]);
  assert.equal(log.request.messageCount, 3);
  // 输入长度含服务端注入的系统提示词，必然大于客户端自带的文本
  assert.ok(log.request.contentLength > "你是 HoloAI".length + "午饭35".length);
  assert.equal(log.response.finishReason, "stop");
  assert.equal(log.response.contentLength, "Mock response for: 午饭35".length);
  const serialized = JSON.stringify(log);
  assert.equal(serialized.includes("午饭35"), false, "日志不含用户正文");
  assert.equal(serialized.includes("你是 HoloAI"), false, "日志不含系统提示词");
  assert.equal(serialized.includes("Mock response for"), false, "日志不含模型输出");
});

test("admin logs page escapes logged content", async () => {
  const app = createTestApp({
    admin: {
      token: "test-admin-token",
    },
  });

  const chatResponse = await app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-holo-device-id": "<script>alert(1)</script>",
    },
    body: JSON.stringify({
      purpose: "chat",
      stream: false,
      messages: [{ role: "user", content: "<script>alert(1)</script>" }],
    }),
  });
  assert.equal(chatResponse.status, 200);

  const pageResponse = await app.request("/admin/logs?token=test-admin-token");
  assert.equal(pageResponse.status, 200);
  assert.match(pageResponse.headers.get("content-security-policy"), /default-src 'none'/);

  const html = await pageResponse.text();
  assert.doesNotMatch(html, /<script>alert\(1\)<\/script>/);
  assert.match(html, /&lt;script&gt;alert\(1\)&lt;\/script&gt;/);
});

test("GET /v1/prompts lists backend-managed prompt types", async () => {
  const app = createTestApp();

  const response = await app.request("/v1/prompts");

  assert.equal(response.status, 200);
  const json = await response.json();
  assert.ok(json.prompts.some((prompt) => prompt.type === "intent_recognition"));
  assert.ok(json.prompts.some((prompt) => prompt.type === "system_prompt"));
});

test("GET /v1/prompts/:type returns prompt content and version", async () => {
  const app = createTestApp();

  const response = await app.request("/v1/prompts/intent_recognition");

  assert.equal(response.status, 200);
  const json = await response.json();
  assert.equal(json.type, "intent_recognition");
  assert.equal(json.version, 38);
  assert.match(json.content, /短意图 Router/);
  assert.match(json.content, /\[HOLO_INTENT_WEIGHT_RECORD_V36\]/);
});

test("intent quantity contract is negotiated per request and preserves the legacy response", async () => {
  const received = [];
  const provider = {
    async complete(request) {
      const system = request.messages[0].content;
      received.push(system);
      const extractedData = { weight: "83", unit: "kg" };
      if (system.includes("[HOLO_INTENT_QUANTITY_V37]")) {
        extractedData.quantityQuote = "八十三公斤";
        extractedData.quantityScope = "体重八十三公斤";
      }
      return {
        choices: [{
          message: { role: "assistant", content: JSON.stringify({
            mode: "single_action",
            items: [{ id: "weight", intent: "record_weight", confidence: 0.99, extractedData }],
            needsClarification: false,
          }) },
        }],
      };
    },
  };
  const app = createTestApp({
    routes: { intent: { provider: "quantity-fixture", model: "intent-fixture", maxTokens: 512 } },
    providerOverrides: new Map([["quantity-fixture", provider]]),
  });
  for (const version of [undefined, "1", "2"]) {
    const response = await app.request("/v1/ai/chat/completions", {
      method: "POST",
      headers: {
        "content-type": "application/json",
        "x-holo-device-id": `intent-quantity-${version}`,
        ...(version === undefined ? {} : { "x-holo-intent-quantity": version }),
      },
      body: JSON.stringify({ purpose: "intent", stream: false, messages: [{ role: "user", content: "体重八十三公斤" }] }),
    });
    assert.equal(response.status, 200);
    const json = await response.json();
    const data = JSON.parse(json.choices[0].message.content).items[0].extractedData;
    assert.deepEqual(data, version === "1"
      ? { weight: "83", unit: "kg", quantityQuote: "八十三公斤", quantityScope: "体重八十三公斤" }
      : { weight: "83", unit: "kg" });
  }
  assert.doesNotMatch(received[0], /HOLO_INTENT_QUANTITY_V37/);
  assert.match(received[1], /HOLO_INTENT_QUANTITY_V37[\s\S]*HOLO_INTENT_TIME_V29/);
  assert.doesNotMatch(received[2], /HOLO_INTENT_QUANTITY_V37/);
});

test("GET /v1/prompts/:type rejects unsupported prompt types", async () => {
  const app = createTestApp();

  const response = await app.request("/v1/prompts/unknown_prompt");

  assert.equal(response.status, 404);
  assert.equal((await response.json()).error.code, "PROMPT_NOT_FOUND");
});

test("POST /v1/ai/chat/completions streams SSE when stream is true", async () => {
  const app = createTestApp();

  const response = await app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-holo-device-id": "device-b",
    },
    body: JSON.stringify({
      purpose: "chat",
      stream: true,
      messages: [{ role: "user", content: "流式" }],
    }),
  });

  assert.equal(response.status, 200);
  assert.equal(response.headers.get("content-type"), "text/event-stream; charset=UTF-8");
  const text = await response.text();
  assert.match(text, /data: .*Mock/);
  assert.match(text, /data: \[DONE\]/);
});

test("chat endpoint rejects client-supplied provider routing fields", async () => {
  const app = createTestApp();

  const response = await app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-holo-device-id": "device-c",
    },
    body: JSON.stringify({
      purpose: "chat",
      baseURL: "https://attacker.example.com/v1",
      model: "client-chosen-model",
      stream: false,
      messages: [{ role: "user", content: "test" }],
    }),
  });

  assert.equal(response.status, 400);
  assert.equal((await response.json()).error.code, "INVALID_CLIENT_ROUTING");
});

// ── Phase 0: Golden tests ──

// 辅助函数：发送 intent 请求并返回解析结果
async function sendIntentGoldenTest(app, input, deviceId) {
  const promptResponse = await app.request("/v1/prompts/intent_recognition");
  assert.equal(promptResponse.status, 200);
  const prompt = await promptResponse.json();

  const response = await app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-holo-device-id": deviceId,
    },
    body: JSON.stringify({
      purpose: "intent",
      stream: false,
      response_format: { type: "json_object" },
      messages: [
        { role: "system", content: prompt.content },
        { role: "user", content: input },
      ],
    }),
  });

  assert.equal(response.status, 200);
  const json = await response.json();
  return JSON.parse(json.choices[0].message.content);
}

test("golden: 今天午饭花了35 → record_expense", async () => {
  const app = createTestApp();
  const parsed = await sendIntentGoldenTest(app, "今天午饭花了35", "golden-expense-1");

  assert.equal(parsed.mode, "single_action");
  assert.equal(parsed.items[0].intent, "record_expense");
  assert.equal(parsed.items[0].extractedData.amount, "35");
  assert.equal(parsed.items[0].extractedData.categoryCandidate, "午饭");
  assert.equal(parsed.items[0].extractedData.transactionDate, "2026-06-03");
});

test("golden: 昨天午饭花了35 → record_expense with transactionDate", async () => {
  const app = createTestApp();
  const parsed = await sendIntentGoldenTest(app, "昨天午饭花了35", "golden-expense-yesterday");

  assert.equal(parsed.mode, "single_action");
  assert.equal(parsed.items[0].intent, "record_expense");
  assert.equal(parsed.items[0].extractedData.amount, "35");
  assert.equal(parsed.items[0].extractedData.categoryCandidate, "午饭");
  assert.equal(parsed.items[0].extractedData.transactionDate, "2026-06-02");
});

test("golden: 发工资 20000 → record_income", async () => {
  const app = createTestApp();
  const parsed = await sendIntentGoldenTest(app, "发工资 20000", "golden-income-1");

  assert.equal(parsed.mode, "single_action");
  assert.equal(parsed.items[0].intent, "record_income");
  assert.equal(parsed.items[0].extractedData.amount, "20000");
  assert.equal(parsed.items[0].extractedData.categoryCandidate, "工资");
});

test("golden: 明天早上提醒我买水 → create_task with reminderDate", async () => {
  const app = createTestApp();
  const parsed = await sendIntentGoldenTest(app, "明天早上提醒我买水", "golden-task-reminder");

  assert.equal(parsed.mode, "single_action");
  assert.equal(parsed.items[0].intent, "create_task");
  assert.ok(parsed.items[0].extractedData.reminderDate, "应有 reminderDate");
  assert.ok(parsed.items[0].extractedData.title.includes("买水"), "title 应包含买水");
});

test("golden: 明天去山姆买牛奶、鸡蛋和纸巾 → create_task with subtasks", async () => {
  const app = createTestApp();
  const parsed = await sendIntentGoldenTest(app, "明天去山姆买牛奶、鸡蛋和纸巾", "golden-task-subtasks");

  assert.equal(parsed.mode, "single_action");
  assert.equal(parsed.items[0].intent, "create_task");
  const title = parsed.items[0].extractedData.title;
  assert.ok(title.includes("山姆") || title.includes("购物"), `title 应包含山姆或购物，实际: ${title}`);
  const subtasks = parsed.items[0].extractedData.subtasks;
  assert.ok(subtasks.includes("买牛奶"), `subtasks 应包含买牛奶，实际: ${subtasks}`);
  assert.ok(subtasks.includes("买鸡蛋"), `subtasks 应包含买鸡蛋，实际: ${subtasks}`);
  assert.ok(subtasks.includes("买纸巾"), `subtasks 应包含买纸巾，实际: ${subtasks}`);
});

test("golden: 今天跑步打卡 → check_in", async () => {
  const app = createTestApp();
  const parsed = await sendIntentGoldenTest(app, "今天跑步打卡", "golden-checkin-1");

  assert.equal(parsed.mode, "single_action");
  assert.equal(parsed.items[0].intent, "check_in");
  assert.equal(parsed.items[0].extractedData.habitName, "跑步");
});

test("golden: 最近一次打车是什么时候 → flexible_data_query", async () => {
  const app = createTestApp();
  const parsed = await sendIntentGoldenTest(app, "最近一次打车是什么时候", "golden-latest-query");

  assert.equal(parsed.mode, "query");
  assert.equal(parsed.items[0].intent, "flexible_data_query");
  assert.equal(parsed.items[0].extractedData.queryDomain, "finance");
  assert.notEqual(parsed.items[0].intent, "query_analysis");
});

test("golden: 分析今年收入结构 → query_analysis", async () => {
  const app = createTestApp();
  const parsed = await sendIntentGoldenTest(app, "分析今年收入结构", "golden-analysis-1");

  assert.equal(parsed.mode, "query");
  assert.equal(parsed.items[0].intent, "query_analysis");
  assert.equal(parsed.items[0].extractedData.analysisDomain, "finance");
  assert.notEqual(parsed.items[0].intent, "flexible_data_query");
});

test("golden: 复盘本月消费 → query_analysis", async () => {
  const app = createTestApp();
  const parsed = await sendIntentGoldenTest(app, "复盘本月消费", "golden-analysis-2");

  assert.equal(parsed.mode, "query");
  assert.equal(parsed.items[0].intent, "query_analysis");
  assert.notEqual(parsed.items[0].intent, "flexible_data_query");
});

test("golden: 你能做什么 → query", async () => {
  const app = createTestApp();
  const parsed = await sendIntentGoldenTest(app, "你能做什么", "golden-query-1");

  assert.equal(parsed.mode, "query");
  assert.equal(parsed.items[0].intent, "query");
  assert.notEqual(parsed.items[0].intent, "flexible_data_query");
  assert.notEqual(parsed.items[0].intent, "query_analysis");
});

// ── End Phase 0: Golden tests ──

test("chat endpoint applies per-device minute rate limit", async () => {
  const app = createTestApp();
  const body = JSON.stringify({
    purpose: "chat",
    stream: false,
    messages: [{ role: "user", content: "rate" }],
  });

  for (let index = 0; index < 2; index += 1) {
    const response = await app.request("/v1/ai/chat/completions", {
      method: "POST",
      headers: {
        "content-type": "application/json",
        "x-holo-device-id": "rate-limited-device",
      },
      body,
    });
    assert.equal(response.status, 200);
  }

  const response = await app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-holo-device-id": "rate-limited-device",
    },
    body,
  });

  assert.equal(response.status, 429);
  assert.equal((await response.json()).error.code, "RATE_LIMITED");
});

test("agent_loop purpose uses route-specific request limits", async () => {
  const app = createTestApp({
    routes: {
      agent_loop: {
        provider: "mock",
        model: "holo-mock",
        temperature: 0.1,
        maxTokens: 512,
        requestLimits: {
          perMinute: 3,
          perDay: 10,
        },
      },
    },
  });
  const body = JSON.stringify({
    purpose: "agent_loop",
    stream: false,
    messages: [{ role: "user", content: "分析最近的开销" }],
  });
  grantPlus("agent-loop-rate-device");

  for (let index = 0; index < 3; index += 1) {
    const response = await app.request("/v1/ai/chat/completions", {
      method: "POST",
      headers: {
        "content-type": "application/json",
        "x-holo-device-id": "agent-loop-rate-device",
      },
      body,
    });
    assert.equal(response.status, 200);
  }

  const response = await app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-holo-device-id": "agent-loop-rate-device",
    },
    body,
  });

  assert.equal(response.status, 429);
  assert.equal((await response.json()).error.code, "RATE_LIMITED");
});

test("agent_loop purpose 被接受并返回 mock agent JSON", async () => {
  const app = createTestApp();

  const response = await app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-holo-device-id": "device-agent",
    },
    body: JSON.stringify({
      purpose: "agent_loop",
      stream: false,
      messages: [{ role: "user", content: "分析最近的开销" }],
    }),
  });

  assert.equal(response.status, 200);
  const json = await response.json();
  const content = json.choices[0].message.content;
  const parsed = JSON.parse(content);
  assert.ok(
    ["need_tools", "need_more_analysis", "final_claims"].includes(parsed.status),
    `agent_loop mock 应返回合法 status，实际 ${parsed.status}`
  );
  assert.equal(parsed.claims[0].displayText, "mock claim");
  assert.equal(parsed.claims[0].type, "observation");
  assert.equal(parsed.claims[0].confidence, 0.5);
});

test("memory purposes have dedicated routes and request limits", () => {
  const config = loadConfig();
  for (const purpose of ["memory_domain_extraction", "memory_cross_domain_fusion"]) {
    const route = config.routes[purpose];
    assert.ok(route, purpose);
    assert.ok(route.requestLimits.perMinute > 0, `${purpose} minute limit`);
    assert.ok(route.requestLimits.perDay > 0, `${purpose} daily limit`);
    assert.ok(route.maxTokens >= 1024, `${purpose} token limit`);
  }
});

test("memory purpose gateway preserves valid and invalid JSON fixtures for local validation", async () => {
  const fixtureProvider = {
    async complete(request) {
      const valid = request.purpose === "memory_domain_extraction";
      const content = valid
        ? JSON.stringify({ candidates: [], counterEvidence: [], supersedes: [] })
        : JSON.stringify({ candidates: [{ evidenceIDs: ["forged-evidence"] }] });
      return {
        id: `fixture-${request.purpose}`,
        provider: "fixture",
        model: request.model,
        choices: [{ index: 0, message: { role: "assistant", content }, finish_reason: "stop" }],
      };
    },
  };
  const app = createTestApp({
    providerOverrides: [["fixture", fixtureProvider]],
    routes: {
      memory_domain_extraction: {
        provider: "fixture", model: "memory-fixture", temperature: 0, maxTokens: 2048,
      },
      memory_cross_domain_fusion: {
        provider: "fixture", model: "memory-fixture", temperature: 0, maxTokens: 2048,
      },
    },
  });

  for (const purpose of ["memory_domain_extraction", "memory_cross_domain_fusion"]) {
    const response = await app.request("/v1/ai/chat/completions", {
      method: "POST",
      headers: {
        "content-type": "application/json",
        "x-holo-device-id": `memory-fixture-${purpose}`,
      },
      body: JSON.stringify({
        purpose,
        stream: false,
        messages: [{ role: "user", content: "{\"schemaVersion\":1}" }],
      }),
    });
    assert.equal(response.status, 200, purpose);
    const json = await response.json();
    const parsed = JSON.parse(json.choices[0].message.content);
    assert.ok(Array.isArray(parsed.candidates), purpose);
  }
});

test("memory domain extraction uses internal streaming while preserving JSON response", async () => {
  let completeCalls = 0;
  let streamCalls = 0;
  const provider = {
    async complete() {
      completeCalls += 1;
      throw new Error("memory extraction should prefer completeViaStream");
    },
    async completeViaStream(request) {
      streamCalls += 1;
      return {
        id: "memory-stream-fixture",
        provider: "fixture",
        model: request.model,
        choices: [{
          index: 0,
          message: {
            role: "assistant",
            content: JSON.stringify({ candidates: [], counterEvidence: [], supersedes: [] }),
          },
          finish_reason: "stop",
        }],
      };
    },
  };
  const app = createTestApp({
    providerOverrides: [["memory-stream", provider]],
    routes: {
      memory_domain_extraction: {
        provider: "memory-stream", model: "memory-stream-model", temperature: 0, maxTokens: 2048,
      },
    },
  });

  const response = await app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-holo-device-id": "memory-stream-device",
    },
    body: JSON.stringify({
      purpose: "memory_domain_extraction",
      stream: false,
      messages: [{ role: "user", content: "{\"schemaVersion\":1}" }],
    }),
  });

  assert.equal(response.status, 200);
  assert.equal(streamCalls, 1);
  assert.equal(completeCalls, 0);
  const parsed = JSON.parse((await response.json()).choices[0].message.content);
  assert.deepEqual(parsed.candidates, []);
});
