import assert from "node:assert/strict";
import { test } from "node:test";
import Database from "better-sqlite3";

import { createApp } from "../src/app.js";
import { createDatabase } from "../src/db/database.js";
import { loadConfig } from "../src/config.js";
import { CHAT_AGENT_TOOLS, CHAT_AGENT_TOOL_NAMES } from "../src/prompts/chatAgentTools.js";
import { createOpenAICompatibleProvider } from "../src/providers/openAICompatibleProvider.js";
import { createFeatureFlagStore } from "../src/subscription/featureFlagStore.js";
import { runMigrations } from "../src/db/migrations.js";

function makeTestConfig(overrides = {}) {
  const base = loadConfig();
  return {
    ...base,
    database: createDatabase({ dbPath: ":memory:" }),
    auth: {
      ...base.auth,
      enforceAppAttest: false,
      enforceDeviceSession: false,
    },
    routes: {
      ...base.routes,
      chat_agent: {
        provider: "stub",
        model: "stub-flash",
        temperature: 0.2,
        maxTokens: 4096,
        reasoningEffort: "low",
      },
      chat: {
        provider: "stub",
        model: "stub-flash",
        temperature: 0.2,
        maxTokens: 4096,
        reasoningEffort: "low",
      },
    },
    ...overrides,
  };
}

test("CHAT_AGENT_TOOLS 真源包含 6 个合法扁平工具定义与全模块扩展动作", () => {
  assert.equal(CHAT_AGENT_TOOLS.length, 6);
  assert.deepEqual(
    CHAT_AGENT_TOOLS.map((t) => t.function.name),
    CHAT_AGENT_TOOL_NAMES,
  );
  for (const tool of CHAT_AGENT_TOOLS) {
    assert.equal(tool.type, "function");
    assert.equal(tool.function.parameters.type, "object");
    assert.ok(Object.keys(tool.function.parameters.properties).length > 0);
  }
  const queryTool = CHAT_AGENT_TOOLS.find((t) => t.function.name === "query_life_data");
  assert.deepEqual(queryTool.function.parameters.properties.domain.enum, [
    "finance",
    "tasks",
    "habits",
    "anniversaries",
    "thoughts",
    "health",
    "goals",
    "focus",
    "memory",
    "matters",
    "calendar",
    "overview",
    "all",
  ]);
  const taskTool = CHAT_AGENT_TOOLS.find((t) => t.function.name === "manage_tasks");
  assert.ok(taskTool.function.parameters.properties.strong_reminder);
  assert.ok(taskTool.function.parameters.properties.planned_start);
  assert.ok(taskTool.function.parameters.properties.action.enum.includes("postpone"));
  assert.ok(taskTool.function.parameters.properties.action.enum.includes("complete_item"));
  // 系统日历（镜像事件可改）：按 ID 精确锁定入口与 iOS 端 ChatAgentToolCatalog 同步
  assert.ok(taskTool.function.parameters.properties.target_task_id);
  const finTool = CHAT_AGENT_TOOLS.find((t) => t.function.name === "manage_finance");
  assert.ok(finTool.function.parameters.properties.action.enum.includes("record_refund"));
  assert.ok(finTool.function.parameters.properties.action.enum.includes("reconcile_account"));
  assert.ok(finTool.function.parameters.properties.action.enum.includes("manage_spending_project"));
  const lifeTool = CHAT_AGENT_TOOLS.find((t) => t.function.name === "manage_life_records");
  assert.ok(lifeTool.function.parameters.properties.strong_reminder);
  assert.ok(lifeTool.function.parameters.properties.action.enum.includes("create_habit"));
  assert.ok(lifeTool.function.parameters.properties.action.enum.includes("create_goal"));
  const focusTool = CHAT_AGENT_TOOLS.find((t) => t.function.name === "manage_focus_and_context");
  assert.ok(focusTool.function.parameters.properties.action.enum.includes("start_focus"));
  assert.ok(focusTool.function.parameters.properties.action.enum.includes("correct_memory"));
  assert.ok(focusTool.function.parameters.properties.action.enum.includes("create_matter"));
});

test("双轨隔离：老 chat 通道拒绝 tools 字段，新 chat_agent 通道放行并透传工具与多轮消息", async () => {
  const capturedRequests = [];
  const stubProvider = {
    passesThroughSSE: false,
    async complete(request) {
      capturedRequests.push(request);
      const hasToolResult = request.messages.some((m) => m.role === "tool");
      if (!hasToolResult) {
        return {
          choices: [
            {
              index: 0,
              message: {
                role: "assistant",
                content: null,
                tool_calls: [
                  {
                    id: "call_1",
                    type: "function",
                    function: {
                      name: "query_life_data",
                      arguments: JSON.stringify({
                        domain: "finance",
                        time_scope: "this_week",
                        query_mode: "budget",
                        keyword: "餐饮",
                      }),
                    },
                  },
                ],
              },
              finish_reason: "tool_calls",
            },
          ],
          usage: { prompt_tokens: 120, completion_tokens: 35, total_tokens: 155 },
        };
      }
      return {
        choices: [
          {
            index: 0,
            message: {
              role: "assistant",
              content: "这周餐饮已经花了 320 元，还在预算内。",
            },
            finish_reason: "stop",
          },
        ],
        usage: { prompt_tokens: 210, completion_tokens: 20, total_tokens: 230 },
      };
    },
    async *stream() {
      yield { choices: [{ delta: { content: "ok" } }] };
    },
  };

  const app = createApp(makeTestConfig({
    providerOverrides: new Map([["stub", stubProvider]]),
  }));

  // 1. 老通道 chat 传 tools 必须被 400 拒绝，保证老轨道契约零污染
  const legacyRes = await app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: { "Content-Type": "application/json", "X-Holo-Device-Id": "dev-legacy" },
    body: JSON.stringify({
      purpose: "chat",
      stream: false,
      tools: CHAT_AGENT_TOOLS,
      messages: [{ role: "user", content: "看看这周餐饮" }],
    }),
  });
  assert.equal(legacyRes.status, 400);

  // 2. 新通道 chat_agent 第 1 轮：携带 tools + profileBrief，返回 tool_calls (content=null)
  const round1 = await app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "X-Holo-Device-Id": "dev-agent-1",
      "X-Holo-Quota-Mode": "credits",
    },
    body: JSON.stringify({
      purpose: "chat_agent",
      stream: false,
      usageActionId: "turn-uuid-001",
      profileBrief: "叫我东林，平时关注餐饮预算。",
      tools: CHAT_AGENT_TOOLS,
      tool_choice: "auto",
      parallel_tool_calls: true,
      messages: [{ role: "user", content: "看看这周餐饮超预算没" }],
    }),
  });
  assert.equal(round1.status, 200);
  const round1Json = await round1.json();
  assert.equal(round1Json.choices[0].finish_reason, "tool_calls");
  assert.equal(round1Json.choices[0].message.content, null);
  assert.equal(round1Json.choices[0].message.tool_calls[0].function.name, "query_life_data");

  // 验证透传参数与服务端 system/profileBrief 注入
  assert.equal(capturedRequests[0].tools.length, 6);
  assert.equal(capturedRequests[0].toolChoice, "auto");
  assert.equal(capturedRequests[0].parallelToolCalls, true);
  assert.ok(capturedRequests[0].messages[0].content.includes("自由对话模式"));
  assert.ok(capturedRequests[0].messages[1].content.includes("叫我东林"));

  // 3. 第 2 轮：回传 assistant(content:null, tool_calls) + role:"tool"(tool_call_id)，复用同一 usageActionId
  const round2 = await app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "X-Holo-Device-Id": "dev-agent-1",
      "X-Holo-Quota-Mode": "credits",
    },
    body: JSON.stringify({
      purpose: "chat_agent",
      stream: false,
      usageActionId: "turn-uuid-001",
      tools: CHAT_AGENT_TOOLS,
      messages: [
        { role: "user", content: "看看这周餐饮超预算没" },
        round1Json.choices[0].message,
        {
          role: "tool",
          tool_call_id: "call_1",
          content: JSON.stringify({ spent: 320, budget: 500, remaining: 180 }),
        },
      ],
    }),
  });
  assert.equal(round2.status, 200);
  const round2Json = await round2.json();
  assert.equal(round2Json.choices[0].finish_reason, "stop");
  assert.ok(round2Json.choices[0].message.content.includes("320"));

  // 4. 验证同一 usageActionId 两轮往返只扣一次 chat 积分（2 分），绝不重扣
  const statusRes = await app.request("/v1/subscription/status", {
    headers: {
      "X-Holo-Device-Id": "dev-agent-1",
      "X-Holo-Quota-Mode": "credits",
    },
  });
  assert.equal(statusRes.status, 200);
  const statusJson = await statusRes.json();
  assert.equal(statusJson.quotas.credits.used, 2, "多轮工具往反复用 usageActionId 必须只扣 2 积分");
});

test("openAICompatibleProvider.completeViaStream 正确汇聚并发 delta.tool_calls 且允许纯 tool_calls 收尾", async () => {
  const originalFetch = globalThis.fetch;
  let capturedBody = null;
  globalThis.fetch = async (_url, init) => {
    capturedBody = JSON.parse(init.body);
    const ssePayload = [
      'data: {"choices":[{"index":0,"delta":{"role":"assistant","tool_calls":[{"index":0,"id":"call_a","type":"function","function":{"name":"manage_tasks","arguments":""}}]}}]}\n\n',
      'data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\\"action\\":\\"update\\""}}]}}]}\n\n',
      'data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":",\\"target_keyword\\":\\"会议\\"}"}},{"index":1,"id":"call_b","type":"function","function":{"name":"query_life_data","arguments":"{\\"domain\\":\\"finance\\"}"}}]}}]}\n\n',
      'data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":100,"completion_tokens":40,"total_tokens":140}}\n\n',
      "data: [DONE]\n\n",
    ].join("");
    const encoder = new TextEncoder();
    const stream = new ReadableStream({
      start(controller) {
        controller.enqueue(encoder.encode(ssePayload));
        controller.close();
      },
    });
    return new Response(stream, { status: 200, headers: { "content-type": "text/event-stream" } });
  };

  try {
    const provider = createOpenAICompatibleProvider({
      apiKey: "test-key",
      baseURL: "https://example.invalid/v1",
    });
    const result = await provider.completeViaStream({
      model: "deepseek-flash",
      messages: [{ role: "user", content: "改会议并查餐饮" }],
      temperature: 0.2,
      maxTokens: 2048,
      reasoningEffort: "low",
      tools: CHAT_AGENT_TOOLS,
      toolChoice: "auto",
      parallelToolCalls: true,
    });

    assert.equal(capturedBody.tools.length, 6);
    assert.equal(capturedBody.tool_choice, "auto");
    assert.equal(capturedBody.parallel_tool_calls, true);
    assert.equal(result.choices[0].finish_reason, "tool_calls");
    assert.equal(result.choices[0].message.content, null);
    assert.equal(result.choices[0].message.tool_calls.length, 2);
    assert.deepEqual(result.choices[0].message.tool_calls[0], {
      id: "call_a",
      type: "function",
      function: { name: "manage_tasks", arguments: '{"action":"update","target_keyword":"会议"}' },
    });
    assert.deepEqual(result.choices[0].message.tool_calls[1], {
      id: "call_b",
      type: "function",
      function: { name: "query_life_data", arguments: '{"domain":"finance"}' },
    });
    assert.equal(result.usage.total_tokens, 140);
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test("Qwen chat_agent 关闭 enableThinking 时向 DashScope 传 enable_thinking:false 且不传 reasoning_effort", async () => {
  const originalFetch = globalThis.fetch;
  let capturedBody = null;
  globalThis.fetch = async (_url, init) => {
    capturedBody = JSON.parse(init.body);
    return new Response(
      JSON.stringify({
        choices: [{ message: { role: "assistant", content: "好的" }, finish_reason: "stop" }],
      }),
      { status: 200, headers: { "content-type": "application/json" } },
    );
  };
  try {
    const provider = createOpenAICompatibleProvider({
      apiKey: "test-key",
      baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1",
    });
    await provider.complete({
      model: "qwen3.7-flash",
      messages: [{ role: "user", content: "明天有什么安排" }],
      temperature: 0.2,
      maxTokens: 2048,
      enableThinking: false,
      reasoningEffort: "low",
      tools: CHAT_AGENT_TOOLS,
    });
    assert.equal(capturedBody.enable_thinking, false);
    assert.equal(capturedBody.reasoning_effort, undefined);
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test("featureFlagStore 注册 chatAgentV1 且默认关闭，可热切换急停", () => {
  const db = new Database(":memory:");
  runMigrations(db);
  const store = createFeatureFlagStore(db);
  assert.equal(store.getAll().chatAgentV1, false);
  store.set("chatAgentV1", true);
  assert.equal(store.getAll().chatAgentV1, true);
  store.set("chatAgentV1", false);
  assert.equal(store.getAll().chatAgentV1, false);
});

test("购物小账接入：query_life_data 与 manage_tasks 同步新增可选参数且保持 6 工具契约", () => {
  assert.equal(CHAT_AGENT_TOOLS.length, 6);
  const queryTool = CHAT_AGENT_TOOLS.find((t) => t.function.name === "query_life_data");
  for (const key of ["item_keyword", "merchant", "account", "category", "analysis_focus", "compare_scope", "top_n"]) {
    assert.ok(queryTool.function.parameters.properties[key], `query_life_data 缺少参数 ${key}`);
  }
  assert.deepEqual(queryTool.function.parameters.properties.analysis_focus.enum, [
    "receipt_items",
    "item_frequency",
    "item_price",
    "item_structure",
    "item_replenishment",
  ]);
  const taskTool = CHAT_AGENT_TOOLS.find((t) => t.function.name === "manage_tasks");
  for (const key of ["reminder_kind", "item_name", "reschedule_confirmed"]) {
    assert.ok(taskTool.function.parameters.properties[key], `manage_tasks 缺少参数 ${key}`);
  }
  assert.deepEqual(taskTool.function.parameters.properties.reminder_kind.enum, ["general", "replenishment"]);
  const finTool = CHAT_AGENT_TOOLS.find((t) => t.function.name === "manage_finance");
  assert.ok(finTool.function.parameters.properties.action.enum.includes("manage_receipt_ai_preferences"));
  for (const key of ["alias_source", "alias_target", "transaction_id"]) {
    assert.ok(finTool.function.parameters.properties[key], `manage_finance 缺少参数 ${key}`);
  }
  for (const key of ["transaction_id", "receipt_scope"]) {
    assert.ok(queryTool.function.parameters.properties[key], `query_life_data 缺少单票锁定参数 ${key}`);
  }
  assert.deepEqual(queryTool.function.parameters.properties.receipt_scope.enum, ["single", "aggregate"]);
});

test("旧客户端与过渡客户端混用新后端时，自动注入版本能力边界提示；新客户端不注入降级提示", async () => {
  const { injectServerPrompt, detectChatAgentReceiptCapabilities } = await import("../src/prompts/serverPromptPolicy.js");
  const { getPrompt } = await import("../src/prompts/promptRegistry.js");
  assert.equal(getPrompt("chat_agent").version, 14);

  // 1. 新客户端：全支持，无降级提示；且问小票问题时按需注入完整购物小账细则
  const fullCaps = detectChatAgentReceiptCapabilities(CHAT_AGENT_TOOLS);
  assert.deepEqual(fullCaps, {
    supportsReceiptAnalytics: true,
    supportsSingleReceiptLock: true,
    supportsReplenishmentReminder: true,
  });
  const newPrompt = injectServerPrompt("chat_agent", [{ role: "user", content: "山姆这单哪三样最贵？" }], {
    clientTools: CHAT_AGENT_TOOLS,
  });
  assert.doesNotMatch(newPrompt.messages[0].content, /【客户端版本能力边界】/);
  assert.match(newPrompt.messages[0].content, /【购物小账与补货专项细则（本轮按需生效）】/);
  assert.match(newPrompt.messages[0].content, /needs_receipt_disambiguation=true/);

  // 1b. 日常极简记账（如「买烟 25」）：不注入 2200+ 字购物小账专项细则，保持上下文轻量聚焦
  const bareExpensePrompt = injectServerPrompt("chat_agent", [{ role: "user", content: "买烟 25" }], {
    clientTools: CHAT_AGENT_TOOLS,
  });
  assert.doesNotMatch(bareExpensePrompt.messages[0].content, /【购物小账与补货专项细则（本轮按需生效）】/);
  assert.doesNotMatch(bareExpensePrompt.messages[0].content, /needs_receipt_disambiguation=true/);
  assert.ok(
    newPrompt.messages[0].content.length - bareExpensePrompt.messages[0].content.length > 2000,
    "日常记账应比小票专项场景显著瘦身 >2000 字",
  );

  // 2. 旧客户端（无购物小账参数）：必须注入明确的不支持提示
  const legacyTools = [
    { type: "function", function: { name: "query_life_data", parameters: { type: "object", properties: { domain: { type: "string" } } } } },
    { type: "function", function: { name: "manage_tasks", parameters: { type: "object", properties: { action: { type: "string" } } } } },
  ];
  const oldPrompt = injectServerPrompt("chat_agent", [{ role: "user", content: "山姆这单哪三样最贵？" }], {
    clientTools: legacyTools,
  });
  assert.match(oldPrompt.messages[0].content, /【强制兼容约束/);
  assert.match(oldPrompt.messages[0].content, /当前版本暂不支持小票单品级 AI 分析或补货提醒/);

  // 3. 过渡客户端（有 analysis_focus 但无 transaction_id / receipt_scope）
  const partialTools = [
    { type: "function", function: { name: "query_life_data", parameters: { type: "object", properties: { analysis_focus: { type: "string" }, item_keyword: { type: "string" } } } } },
    { type: "function", function: { name: "manage_tasks", parameters: { type: "object", properties: { reminder_kind: { type: "string" }, item_name: { type: "string" } } } } },
  ];
  const partialPrompt = injectServerPrompt("chat_agent", [{ role: "user", content: "山姆这单哪三样最贵？" }], {
    clientTools: partialTools,
  });
  assert.match(partialPrompt.messages[0].content, /暂不支持按单票 ID 精确锁定单张小票/);
});
