// AI2 · 供应商适配器的上游失败分类与请求体构造（2026-12-19 后端优化执行包 A2.2 第 3 条）
//
// 此前所有非成功响应一律压成 MODEL_UNAVAILABLE：调用方分不清「模型不存在」和「路上抖了
// 一下」，只能无脑重试——线上周期回放连续三轮 400 重试的来源之一。本文件锁定：
//   1) 每类上游情况归到哪一类、可不可重试（分类只在错误对象上，不进公开错误协议）；
//   2) 上游响应体不读不存（不进 message、不进 details）；
//   3) 超时是运输参数，不再作为 JSON 字段发给上游；
//   4) 请求体按供应商能力构造。
// 全部走桩 fetch（.invalid 域名），零外网连接。
import assert from "node:assert/strict";
import { test } from "node:test";

import {
  UPSTREAM_FAILURE,
  classifyUpstreamStatus,
  createOpenAICompatibleProvider,
  describeUpstreamFailure,
} from "../src/providers/openaiCompatibleProvider.js";

const BASE = { baseURL: "https://upstream.invalid/v1", apiKey: "test-key" };
const SECRET = "SYNTH-UPSTREAM-BODY-MARKER";

function request(overrides = {}) {
  return {
    model: "test-model",
    messages: [{ role: "user", content: "合成请求" }],
    temperature: 0,
    maxTokens: 1024,
    ...overrides,
  };
}

async function withFetch(handler, run) {
  const original = globalThis.fetch;
  const seen = [];
  globalThis.fetch = async (url, init) => {
    seen.push({ url: String(url), body: JSON.parse(init.body), signal: init.signal });
    return handler({ url: String(url), init });
  };
  try {
    return await run(seen);
  } finally {
    globalThis.fetch = original;
  }
}

const errorBody = (status, headers = {}) => new Response(
  JSON.stringify({ error: { message: `Model Not Exist ${SECRET}` } }),
  { status, headers: { "content-type": "application/json", ...headers } },
);

async function capture(handler, overrides) {
  let error;
  await withFetch(handler, async () => {
    try {
      await createOpenAICompatibleProvider(BASE).complete(request(overrides));
    } catch (caught) {
      error = caught;
    }
  });
  assert.ok(error, "应当抛出错误");
  return error;
}

test("确定性拒绝（400/404/422）：归 deterministic、不可重试，公开错误码维持 MODEL_UNAVAILABLE", async () => {
  for (const status of [400, 404, 422]) {
    const error = await capture(() => errorBody(status));
    assert.equal(error.name, "GatewayError", `上游 ${status}`);
    assert.equal(error.code, "MODEL_UNAVAILABLE", `上游 ${status} 公开错误码不变`);
    assert.equal(error.status, 503, `上游 ${status} 公开状态码不变`);
    assert.equal(error.upstreamStatus, status);
    assert.equal(error.failureClass, UPSTREAM_FAILURE.DETERMINISTIC);
    assert.equal(error.retryable, false);
  }
});

test("上游鉴权失败（401/403）：归 auth、不可重试，公开错误码维持 UPSTREAM_AUTH_FAILED", async () => {
  for (const status of [401, 403]) {
    const error = await capture(() => errorBody(status));
    assert.equal(error.code, "UPSTREAM_AUTH_FAILED");
    assert.equal(error.status, 503);
    assert.equal(error.upstreamStatus, status);
    assert.equal(error.failureClass, UPSTREAM_FAILURE.AUTH);
    assert.equal(error.retryable, false);
  }
});

test("限流（429）：归 rate_limited、可重试，并带出服务端要求的等待时长", async () => {
  const seconds = await capture(() => errorBody(429, { "retry-after": "7" }));
  assert.equal(seconds.failureClass, UPSTREAM_FAILURE.RATE_LIMITED);
  assert.equal(seconds.retryable, true);
  assert.equal(seconds.retryAfterMs, 7_000);
  assert.equal(seconds.upstreamStatus, 429);

  // 无 Retry-After 头：没有等待时长，由调用方按自己的退避策略决定
  const none = await capture(() => errorBody(429));
  assert.equal(none.retryAfterMs, undefined);

  // 异常超大值不照单全收（解析上限 10 分钟）
  const capped = await capture(() => errorBody(429, { "retry-after": "86400" }));
  assert.equal(capped.retryAfterMs, 10 * 60 * 1000);
});

test("上游临时故障（500/502/503/504/408/409）：归 transient、可重试", async () => {
  for (const status of [500, 502, 503, 504, 408, 409]) {
    const error = await capture(() => errorBody(status));
    assert.equal(error.code, "MODEL_UNAVAILABLE", `上游 ${status}`);
    assert.equal(error.failureClass, UPSTREAM_FAILURE.TRANSIENT, `上游 ${status}`);
    assert.equal(error.retryable, true, `上游 ${status}`);
    assert.equal(error.upstreamStatus, status);
  }
});

test("上游响应体不读不存：不进 message、不进 details，错误连接被取消释放", async () => {
  let cancelled = 0;
  const error = await capture(({ init }) => {
    const response = errorBody(400);
    const cancel = response.body.cancel.bind(response.body);
    response.body.cancel = () => { cancelled += 1; return cancel(); };
    return response;
  });
  assert.equal(error.message, "Upstream returned 400");
  assert.equal(error.details, null, "分类元数据不得进 details（details 会随公开错误响应下发）");
  assert.ok(!JSON.stringify(error).includes(SECRET), "上游正文不得进入错误对象");
  assert.equal(cancelled, 1, "错误响应体应被取消以释放连接");
});

test("连接中断（fetch 抛网络错误）：归 network、可重试，原始错误文案不外泄", async () => {
  const error = await capture(() => { throw new TypeError(`fetch failed ${SECRET}`); });
  assert.equal(error.name, "GatewayError");
  assert.equal(error.code, "MODEL_UNAVAILABLE");
  assert.equal(error.status, 503);
  assert.equal(error.failureClass, UPSTREAM_FAILURE.NETWORK);
  assert.equal(error.retryable, true);
  assert.equal(error.upstreamStatus, undefined);
  assert.ok(!error.message.includes(SECRET));
});

test("请求超时：归 timeout、标记「已发出结果不明」，公开错误码维持 UPSTREAM_TIMEOUT", async () => {
  let waited;
  const startedAt = Date.now();
  const error = await capture(({ init }) => new Promise((_, reject) => {
    init.signal.addEventListener("abort", () => {
      waited = Date.now() - startedAt;
      reject(Object.assign(new Error("The operation was aborted"), { name: "AbortError" }));
    }, { once: true });
  }), { timeoutMs: 20 });

  assert.equal(error.code, "UPSTREAM_TIMEOUT");
  assert.equal(error.status, 504);
  assert.equal(error.failureClass, UPSTREAM_FAILURE.TIMEOUT);
  assert.equal(error.outcomeUnknown, true, "请求已完整发出，上游可能已生成并计费");
  assert.ok(waited >= 15 && waited < 2_000, `应按调用方的超时时长中止（实际 ${waited}ms）`);
});

test("客户端断开：归 client_abort、不可重试，公开错误码维持 CLIENT_ABORTED", async () => {
  const controller = new AbortController();
  let error;
  await withFetch(({ init }) => new Promise((_, reject) => {
    init.signal.addEventListener("abort", () => {
      reject(Object.assign(new Error("The operation was aborted"), { name: "AbortError" }));
    }, { once: true });
    controller.abort();
  }), async () => {
    try {
      await createOpenAICompatibleProvider(BASE).complete(request({ clientSignal: controller.signal }));
    } catch (caught) {
      error = caught;
    }
  });
  assert.equal(error.code, "CLIENT_ABORTED");
  assert.equal(error.status, 499);
  assert.equal(error.failureClass, UPSTREAM_FAILURE.CLIENT_ABORT);
  assert.equal(error.retryable, false);
});

test("上游 200 但响应体不是 JSON：归 malformed_response、可重试", async () => {
  const error = await capture(() => new Response("<html>bad gateway</html>", { status: 200 }));
  assert.equal(error.code, "MODEL_UNAVAILABLE");
  assert.equal(error.failureClass, UPSTREAM_FAILURE.MALFORMED);
  assert.equal(error.retryable, true);
});

test("超时是运输参数：不再作为 JSON 字段发给上游，且仍按调用方给的时长生效", async () => {
  const ok = () => new Response(JSON.stringify({
    choices: [{ index: 0, message: { role: "assistant", content: "ok" }, finish_reason: "stop" }],
    usage: { prompt_tokens: 1, completion_tokens: 1 },
  }), { status: 200 });
  let result;
  let sent;
  await withFetch(() => ok(), async (seen) => {
    result = await createOpenAICompatibleProvider(BASE).complete(request({ timeoutMs: 120_000 }));
    sent = seen[0];
  });

  assert.equal(result.choices[0].message.content, "ok");
  assert.equal(Object.hasOwn(sent.body, "timeoutMs"), false, "timeoutMs 不得出现在上游请求体里");
  assert.equal(sent.url, "https://upstream.invalid/v1/chat/completions");
});

test("请求体按供应商能力构造：不声明时沿用既有行为，声明后按声明", async () => {
  const ok = () => new Response(JSON.stringify({ choices: [{ message: { content: "ok" } }] }), { status: 200 });
  const bodyWith = async (config, overrides) => {
    let body;
    await withFetch(() => ok(), async (seen) => {
      await createOpenAICompatibleProvider(config).complete(request(overrides));
      body = seen[0].body;
    });
    return body;
  };
  const json = { type: "json_object" };

  // 未声明能力（现状）：显式要求 JSON 模式就带 response_format
  assert.deepEqual((await bodyWith(BASE, { responseFormat: json })).response_format, json);
  assert.equal(Object.hasOwn(await bodyWith(BASE, {}), "response_format"), false);

  // 声明不支持 JSON 模式：不强塞 json_object
  const noJson = await bodyWith({ ...BASE, capabilities: { jsonMode: false } }, { responseFormat: json });
  assert.equal(Object.hasOwn(noJson, "response_format"), false);

  // 未声明能力（现状）：模型名含 qwen 且带 enableThinking → enable_thinking；其余 → reasoning_effort
  assert.deepEqual(
    (({ enable_thinking, reasoning_effort }) => ({ enable_thinking, reasoning_effort }))(
      await bodyWith(BASE, { model: "qwen3.7-flash", enableThinking: false, reasoningEffort: "low" }),
    ),
    { enable_thinking: false, reasoning_effort: undefined },
  );
  assert.equal(
    (await bodyWith(BASE, { model: "deepseek-flash", reasoningEffort: "medium" })).reasoning_effort,
    "medium",
  );

  // 声明关闭思考档：两种思考参数都不发
  const noThinking = await bodyWith({ ...BASE, capabilities: { thinking: "none" } },
    { model: "qwen3.7-flash", enableThinking: true, reasoningEffort: "low" });
  assert.equal(Object.hasOwn(noThinking, "enable_thinking"), false);
  assert.equal(Object.hasOwn(noThinking, "reasoning_effort"), false);

  // 显式指定走 reasoning_effort：即使模型名含 qwen 也不发 enable_thinking
  const effortOnly = await bodyWith({ ...BASE, capabilities: { thinking: "reasoning_effort" } },
    { model: "qwen3.7-flash", enableThinking: true, reasoningEffort: "low" });
  assert.equal(Object.hasOwn(effortOnly, "enable_thinking"), false);
  assert.equal(effortOnly.reasoning_effort, "low");
});

test("classifyUpstreamStatus 与 describeUpstreamFailure：纯函数口径一致、摘要只含受控字段", () => {
  assert.equal(classifyUpstreamStatus(400).retryable, false);
  assert.equal(classifyUpstreamStatus(429).failureClass, "rate_limited");
  assert.equal(classifyUpstreamStatus(503).retryable, true);

  assert.deepEqual(describeUpstreamFailure({ code: "MODEL_UNAVAILABLE", status: 503, upstreamStatus: 400, failureClass: "deterministic", message: `带正文的错误 ${SECRET}`, details: { secret: SECRET } }), {
    code: "MODEL_UNAVAILABLE", status: 503, upstreamStatus: 400, failureClass: "deterministic",
  });
  assert.deepEqual(describeUpstreamFailure(null), { code: "UPSTREAM_ERROR" });
  assert.deepEqual(describeUpstreamFailure(new TypeError("x")), { code: "UPSTREAM_ERROR" });
});
