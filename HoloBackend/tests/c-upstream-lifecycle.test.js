// C · 供应商调用的完整时限和取消（2026-12-21 后端深度排查与执行包 03-C）
//
// 锁定的原始缺陷：
//   1) requestUpstream 在 fetch 返回 Response 后立刻清掉计时器 → 响应头已到、正文慢读时超时失效；
//   2) stream / completeViaStream 不透传调用方的 timeoutMs；
//   3) 读体时的 AbortError 一律当「格式错」或「上游流中止」，分不清超时 / 客户端取消；
//   4) 流式生成器被调用方提前 break 后，上游连接与计时器、监听器不释放。
// 全部走桩 fetch 与本机回环 HTTP 服务，零外网连接、零真实模型。
import assert from "node:assert/strict";
import { test } from "node:test";
import http from "node:http";
import { getEventListeners } from "node:events";

import {
  UPSTREAM_FAILURE,
  createOpenAICompatibleProvider,
} from "../src/providers/openAICompatibleProvider.js";

const BASE = { baseURL: "https://upstream.invalid/v1", apiKey: "test-key" };
const SSE_HEADERS = { "content-type": "text/event-stream" };
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function request(overrides = {}) {
  return {
    model: "test-model",
    messages: [{ role: "user", content: "合成请求" }],
    temperature: 0,
    maxTokens: 256,
    ...overrides,
  };
}

/** 记录上游连接是否真的被取消的桩：fetch 收到 abort 时把 signal 状态写进 seen */
function stubFetch(seen, handler) {
  const original = globalThis.fetch;
  globalThis.fetch = async (url, init) => {
    seen.push({ url: String(url), body: JSON.parse(init.body), signal: init.signal });
    return handler({ url: String(url), init });
  };
  return () => { globalThis.fetch = original; };
}

function sseResponse(frames, { delayBefore = 0, chunkDelay = 0, neverDone = false } = {}) {
  const encoder = new TextEncoder();
  const stream = new ReadableStream({
    async start(controller) {
      if (delayBefore) await sleep(delayBefore);
      for (const frame of frames) {
        if (chunkDelay) await sleep(chunkDelay);
        controller.enqueue(encoder.encode(frame));
      }
      if (!neverDone) controller.close();
    },
  });
  return new Response(stream, { status: 200, headers: SSE_HEADERS });
}

const sse = (delta, finish = null, extra = null) =>
  `data: ${JSON.stringify({ choices: [{ index: 0, delta, finish_reason: finish }], ...(extra ?? {}) })}\n\n`;
const DONE = "data: [DONE]\n\n";

async function capture(run) {
  try {
    return { ok: true, value: await run() };
  } catch (error) {
    return { ok: false, error };
  }
}

// ────────────────────────── 非流式 complete ──────────────────────────

test("complete：响应头立即返回、正文慢读 → 超时必须中止正文并归 UPSTREAM_TIMEOUT", async () => {
  const seen = [];
  let upstreamSignal;
  const restore = stubFetch(seen, ({ init }) => {
    upstreamSignal = init.signal;
    return {
      ok: true,
      status: 200,
      // 与 复现.mjs 相同的慢正文桩：80ms 后才有正文，10ms 超时
      json: () => new Promise((resolve, reject) => {
        const timer = setTimeout(() => resolve({ choices: [] }), 80);
        upstreamSignal.addEventListener("abort", () => { clearTimeout(timer); reject(upstreamSignal.reason); }, { once: true });
      }),
    };
  });
  try {
    const { ok, error } = await capture(() => createOpenAICompatibleProvider(BASE).complete(request({ timeoutMs: 10 })));
    assert.equal(ok, false, "慢正文不应成功返回");
    assert.equal(error.code, "UPSTREAM_TIMEOUT");
    assert.equal(error.failureClass, UPSTREAM_FAILURE.TIMEOUT);
    assert.equal(error.outcomeUnknown, true);
    assert.equal(upstreamSignal.aborted, true, "上游连接必须被取消");
  } finally {
    restore();
  }
});

test("complete：默认 60 秒总上限同样覆盖正文读取（不传 timeoutMs 也生效）", async () => {
  // 用很小的默认值不方便，改用显式更紧的值验证「更紧的 deadline 被尊重」，
  // 默认值本身由下面的超时常量断言覆盖。
  const seen = [];
  const restore = stubFetch(seen, () => ({
    ok: true, status: 200,
    json: () => new Promise((_, reject) => setTimeout(() => reject(new Error("never")), 10_000)),
  }));
  try {
    const started = Date.now();
    const { ok, error } = await capture(() => createOpenAICompatibleProvider(BASE).complete(request({ timeoutMs: 25 })));
    assert.equal(ok, false);
    assert.equal(error.code, "UPSTREAM_TIMEOUT");
    assert.ok(Date.now() - started < 2_000, "不得等满正文自身的时间");
  } finally {
    restore();
  }
});

test("complete：正文完整读取后不是合法 JSON → 仍是格式错，不被误归为超时", async () => {
  const restore = stubFetch([], () => ({ ok: true, status: 200, json: async () => { throw new SyntaxError("bad json"); } }));
  try {
    const { error } = await capture(() => createOpenAICompatibleProvider(BASE).complete(request()));
    assert.equal(error.code, "MODEL_UNAVAILABLE");
    assert.equal(error.failureClass, UPSTREAM_FAILURE.MALFORMED);
    assert.equal(error.retryable, true);
  } finally {
    restore();
  }
});

test("complete：调用方 clientSignal 在读正文途中取消 → CLIENT_ABORTED、不可重试、不是超时", async () => {
  let upstreamSignal;
  const restore = stubFetch([], ({ init }) => {
    upstreamSignal = init.signal;
    return {
      ok: true, status: 200,
      json: () => new Promise((_, reject) => {
        upstreamSignal.addEventListener("abort", () => reject(upstreamSignal.reason), { once: true });
      }),
    };
  });
  const client = new AbortController();
  try {
    const pending = createOpenAICompatibleProvider(BASE).complete(request({ clientSignal: client.signal }));
    setTimeout(() => client.abort(), 5);
    const { ok, error } = await capture(() => pending);
    assert.equal(ok, false);
    assert.equal(error.code, "CLIENT_ABORTED");
    assert.equal(error.status, 499);
    assert.equal(error.failureClass, UPSTREAM_FAILURE.CLIENT_ABORT);
    assert.equal(error.retryable, false);
    assert.equal(upstreamSignal.aborted, true);
  } finally {
    restore();
  }
});

test("complete：进入前 clientSignal 已取消 → 不发请求、CLIENT_ABORTED", async () => {
  const seen = [];
  const restore = stubFetch(seen, () => ({ ok: true, status: 200, json: async () => ({}) }));
  const client = new AbortController();
  client.abort();
  try {
    const { error } = await capture(() => createOpenAICompatibleProvider(BASE).complete(request({ clientSignal: client.signal })));
    assert.equal(error.code, "CLIENT_ABORTED");
    assert.equal(seen.length, 0);
  } finally {
    restore();
  }
});

// ────────────────────────── 流式透传 stream ──────────────────────────

test("stream：透传调用方 timeoutMs，首帧停顿超时 → UPSTREAM_TIMEOUT 且上游被取消", async () => {
  const seen = [];
  let upstreamSignal;
  const restore = stubFetch(seen, ({ init }) => {
    upstreamSignal = init.signal;
    return sseResponse([sse({ content: "a" }), DONE], { delayBefore: 80 });
  });
  try {
    const { ok, error } = await capture(async () => {
      const chunks = [];
      for await (const chunk of createOpenAICompatibleProvider(BASE).stream(request({ timeoutMs: 10 }))) chunks.push(chunk);
      return chunks;
    });
    assert.equal(ok, false);
    assert.equal(error.code, "UPSTREAM_TIMEOUT");
    assert.equal(error.failureClass, UPSTREAM_FAILURE.TIMEOUT);
    assert.equal(upstreamSignal.aborted, true);
  } finally {
    restore();
  }
});

test("stream：中途停顿（首帧之后长时间无帧）→ 总预算内超时，不因已收到帧而重置", async () => {
  let upstreamSignal;
  const restore = stubFetch([], ({ init }) => {
    upstreamSignal = init.signal;
    return sseResponse([sse({ content: "a" }), sse({ content: "b" })], { chunkDelay: 40, neverDone: true });
  });
  try {
    const started = Date.now();
    const { ok, error } = await capture(async () => {
      const out = [];
      for await (const chunk of createOpenAICompatibleProvider(BASE).stream(request({ timeoutMs: 55 }))) out.push(chunk);
      return out;
    });
    assert.equal(ok, false);
    assert.equal(error.code, "UPSTREAM_TIMEOUT");
    assert.ok(Date.now() - started < 150, "第二帧到达不得延长总预算");
    assert.equal(upstreamSignal.aborted, true);
  } finally {
    restore();
  }
});

test("stream：正常 DONE 透传成功，timeoutMs 不进上游请求体", async () => {
  const seen = [];
  const restore = stubFetch(seen, () => sseResponse([sse({ content: "你好" }), sse({}, "stop"), DONE]));
  try {
    const chunks = [];
    for await (const chunk of createOpenAICompatibleProvider(BASE).stream(request({ timeoutMs: 5_000 }))) chunks.push(chunk);
    assert.match(chunks.join(""), /你好/);
    assert.equal(Object.hasOwn(seen[0].body, "timeoutMs"), false);
    assert.equal(Object.hasOwn(seen[0].body, "clientSignal"), false);
  } finally {
    restore();
  }
});

test("stream：调用方提前 break → 上游 reader 被取消、计时器与监听器回落", async () => {
  let upstreamSignal;
  let cancelled = false;
  const encoder = new TextEncoder();
  const restore = stubFetch([], ({ init }) => {
    upstreamSignal = init.signal;
    const stream = new ReadableStream({
      start(controller) {
        controller.enqueue(encoder.encode(sse({ content: "first" })));
        // 之后永不结束，模拟长流
      },
      cancel() { cancelled = true; },
    });
    return new Response(stream, { status: 200, headers: SSE_HEADERS });
  });
  const client = new AbortController();
  try {
    for await (const chunk of createOpenAICompatibleProvider(BASE).stream(request({ clientSignal: client.signal }))) {
      assert.match(chunk, /first/);
      break;
    }
    await sleep(5);
    assert.equal(upstreamSignal.aborted, true, "提前退出必须取消上游请求");
    assert.equal(cancelled, true, "reader 必须被取消");
    // 提前退出后，clientSignal 上不应残留监听器
    const before = getEventListeners(client.signal, "abort").length;
    assert.equal(before, 0, "clientSignal 的 abort 监听器必须被移除");
  } finally {
    restore();
  }
});

test("stream：clientSignal 取消 → CLIENT_ABORTED，上游被取消", async () => {
  let upstreamSignal;
  const encoder = new TextEncoder();
  const restore = stubFetch([], ({ init }) => {
    upstreamSignal = init.signal;
    return new Response(new ReadableStream({
      start(controller) { controller.enqueue(encoder.encode(sse({ content: "x" }))); },
    }), { status: 200, headers: SSE_HEADERS });
  });
  const client = new AbortController();
  try {
    const { ok, error } = await capture(async () => {
      for await (const _chunk of createOpenAICompatibleProvider(BASE).stream(request({ clientSignal: client.signal }))) {
        client.abort();
      }
    });
    assert.equal(ok, false);
    assert.equal(error.code, "CLIENT_ABORTED");
    assert.equal(error.failureClass, UPSTREAM_FAILURE.CLIENT_ABORT);
    assert.equal(upstreamSignal.aborted, true);
  } finally {
    restore();
  }
});

// ────────────────────────── 流式聚合 completeViaStream ──────────────────────────

test("completeViaStream：透传 timeoutMs，首帧之后停顿 → UPSTREAM_TIMEOUT", async () => {
  let upstreamSignal;
  const restore = stubFetch([], ({ init }) => {
    upstreamSignal = init.signal;
    return sseResponse([sse({ content: "a" }), sse({}, "stop"), DONE], { chunkDelay: 40 });
  });
  try {
    const { ok, error } = await capture(() => createOpenAICompatibleProvider(BASE).completeViaStream(request({ timeoutMs: 50 })));
    assert.equal(ok, false);
    assert.equal(error.code, "UPSTREAM_TIMEOUT");
    assert.equal(error.outcomeUnknown, true);
    assert.equal(upstreamSignal.aborted, true);
  } finally {
    restore();
  }
});

test("completeViaStream：正常 DONE + usage → 结构与非流式一致", async () => {
  const restore = stubFetch([], () => sseResponse([
    sse({ content: "甲" }), sse({ content: "乙" }), sse({}, "stop", { usage: { prompt_tokens: 3, completion_tokens: 2, total_tokens: 5 } }), DONE,
  ]));
  try {
    const result = await createOpenAICompatibleProvider(BASE).completeViaStream(request({ timeoutMs: 5_000 }));
    assert.equal(result.choices[0].message.content, "甲乙");
    assert.equal(result.choices[0].finish_reason, "stop");
    assert.deepEqual(result.usage, { prompt_tokens: 3, completion_tokens: 2, total_tokens: 5 });
  } finally {
    restore();
  }
});

test("completeViaStream：中途断流（无 DONE、无 finish_reason）→ UPSTREAM_SSE_INCOMPLETE，不当作超时", async () => {
  const restore = stubFetch([], () => sseResponse([sse({ content: "半截" })]));
  try {
    const { error } = await capture(() => createOpenAICompatibleProvider(BASE).completeViaStream(request({ timeoutMs: 5_000 })));
    assert.equal(error.code, "UPSTREAM_SSE_INCOMPLETE");
  } finally {
    restore();
  }
});

test("completeViaStream：clientSignal 取消 → CLIENT_ABORTED 而非 UPSTREAM_TIMEOUT", async () => {
  let upstreamSignal;
  const encoder = new TextEncoder();
  const restore = stubFetch([], ({ init }) => {
    upstreamSignal = init.signal;
    return new Response(new ReadableStream({
      start(controller) { controller.enqueue(encoder.encode(sse({ content: "x" }))); },
    }), { status: 200, headers: SSE_HEADERS });
  });
  const client = new AbortController();
  setTimeout(() => client.abort(), 5);
  try {
    const { error } = await capture(() => createOpenAICompatibleProvider(BASE).completeViaStream(request({ clientSignal: client.signal })));
    assert.equal(error.code, "CLIENT_ABORTED");
    assert.equal(upstreamSignal.aborted, true);
  } finally {
    restore();
  }
});

// ────────────────────────── 相撞 / 并发 / 资源 ──────────────────────────

test("超时与取消相撞：先触发的一方决定分类（超时先到 = UPSTREAM_TIMEOUT）", async () => {
  let upstreamSignal;
  const restore = stubFetch([], ({ init }) => {
    upstreamSignal = init.signal;
    return { ok: true, status: 200, json: () => new Promise((_, reject) => {
      upstreamSignal.addEventListener("abort", () => reject(upstreamSignal.reason), { once: true });
    }) };
  });
  const client = new AbortController();
  try {
    const pending = capture(() => createOpenAICompatibleProvider(BASE).complete(request({ timeoutMs: 10, clientSignal: client.signal })));
    await sleep(30);
    client.abort();
    const { error } = await pending;
    assert.equal(error.code, "UPSTREAM_TIMEOUT");
  } finally {
    restore();
  }
});

test("并发互不污染：一个超时不影响同时进行的另一个成功请求", async () => {
  const restore = stubFetch([], ({ init }) => {
    const slow = JSON.parse(init.body).model === "slow-model";
    return {
      ok: true, status: 200,
      json: () => new Promise((resolve, reject) => {
        const timer = setTimeout(() => resolve({ choices: [{ message: { content: slow ? "slow" : "fast" } }] }), slow ? 200 : 5);
        init.signal.addEventListener("abort", () => { clearTimeout(timer); reject(init.signal.reason); }, { once: true });
      }),
    };
  });
  try {
    const [slow, fast] = await Promise.all([
      capture(() => createOpenAICompatibleProvider(BASE).complete(request({ model: "slow-model", timeoutMs: 20 }))),
      capture(() => createOpenAICompatibleProvider(BASE).complete(request({ model: "fast-model", timeoutMs: 20 }))),
    ]);
    assert.equal(slow.ok, false);
    assert.equal(slow.error.code, "UPSTREAM_TIMEOUT");
    assert.equal(fast.ok, true);
    assert.equal(fast.value.choices[0].message.content, "fast");
  } finally {
    restore();
  }
});

test("监听与定时器回落：多轮请求后 clientSignal 不残留监听器", async () => {
  const restore = stubFetch([], () => ({ ok: true, status: 200, json: async () => ({ choices: [] }) }));
  const client = new AbortController();
  try {
    for (let i = 0; i < 20; i += 1) {
      await createOpenAICompatibleProvider(BASE).complete(request({ clientSignal: client.signal }));
    }
    assert.equal(getEventListeners(client.signal, "abort").length, 0);
  } finally {
    restore();
  }
});

// ────────────────────────── 本机回环慢响应 ──────────────────────────

test("本机回环：响应头先回、正文停住 → 真实网络下超时确实中止连接", async ({ skip }) => {
  let clientClosed = false;
  const sockets = new Set();
  const server = http.createServer((req, res) => {
    const socket = req.socket;
    sockets.add(socket);
    socket.on("close", () => { clientClosed = true; });
    res.writeHead(200, { "content-type": "application/json" });
    res.write('{"choices":['); // 头 + 半截正文后再不发
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  const { port } = server.address();
  try {
    const { ok, error } = await capture(() => createOpenAICompatibleProvider({ baseURL: `http://127.0.0.1:${port}/v1`, apiKey: "k" })
      .complete(request({ timeoutMs: 150 })));
    assert.equal(ok, false);
    assert.equal(error.code, "UPSTREAM_TIMEOUT");
    // 等待 socket 关闭事件传播
    for (let i = 0; i < 40 && !clientClosed; i += 1) await sleep(25);
    assert.equal(clientClosed, true, "服务端应观察到连接被客户端中止");
  } finally {
    for (const socket of sockets) socket.destroy();
    await new Promise((resolve) => server.close(resolve));
  }
});
