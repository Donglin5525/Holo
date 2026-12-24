import assert from "node:assert/strict";
import { test } from "node:test";
import { createServer } from "node:http";
import { WebSocketServer, WebSocket } from "ws";

import { createDashScopeAsrProvider } from "../src/providers/dashScopeAsrProvider.js";
import { createApp } from "../src/app.js";
import { createDatabase } from "../src/db/database.js";

// 2026-12-22 P2-09：语音识别把客户端取消传到上游，及时释放 WebSocket、计时器与额度预留。
// 用本机回环上的假 DashScope 服务器（合成 PCM），不连接任何真实供应商。

/** 假 DashScope：按脚本应答；记录连接数与关闭情况。 */
async function startFakeDashScope({ script = "complete", holdOpen = false } = {}) {
  const server = createServer();
  const wss = new WebSocketServer({ server });
  const state = { connections: 0, closed: 0, receivedAppends: 0, sockets: new Set() };
  wss.on("connection", (socket) => {
    state.connections += 1;
    state.sockets.add(socket);
    socket.on("close", () => { state.closed += 1; state.sockets.delete(socket); });
    socket.on("message", (raw) => {
      let event;
      try { event = JSON.parse(raw.toString("utf8")); } catch { return; }
      if (event.type === "input_audio_buffer.append") state.receivedAppends += 1;
      if (event.type === "session.finish") {
        if (script === "closeSilently") { socket.close(); return; }
        if (script === "hold") return;
        socket.send(JSON.stringify({ type: "conversation.item.input_audio_transcription.completed", transcript: "合成识别文本" }));
      }
    });
    socket.send(JSON.stringify({ type: "session.created" }));
    socket.send(JSON.stringify({ type: "session.updated" }));
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  const { port } = server.address();
  const close = () => new Promise((resolve) => {
    for (const socket of state.sockets) socket.terminate();
    wss.close(() => server.close(() => resolve()));
  });
  return { url: `ws://127.0.0.1:${port}`, state, close };
}

const AUDIO = Buffer.alloc(3200 * 3, 1);
const makeProvider = (url, extra = {}) => createDashScopeAsrProvider({
  dashscopeApiKey: "synthetic-key", dashscopeWebSocketURL: `${url}/x`, model: "synthetic-asr",
  sampleRate: 16000, language: "zh", ...extra,
});
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function waitFor(predicate, timeoutMs = 2000) {
  const startedAt = Date.now();
  while (!predicate()) {
    if (Date.now() - startedAt > timeoutMs) throw new Error("等待条件超时");
    await sleep(5);
  }
}

test("正常识别：拿到结果后连接关闭、无遗留", async () => {
  const upstream = await startFakeDashScope();
  try {
    const result = await makeProvider(upstream.url).transcribe({ audio: AUDIO, fileName: "a.wav", mimeType: "audio/wav", locale: "zh" });
    assert.equal(result.text, "合成识别文本");
    assert.equal(upstream.state.connections, 1);
    await waitFor(() => upstream.state.closed === 1);
    assert.ok(upstream.state.receivedAppends > 0);
  } finally { await upstream.close(); }
});

test("连接前取消：不建立任何连接，直接按客户端取消结束", async () => {
  const upstream = await startFakeDashScope();
  try {
    const controller = new AbortController();
    controller.abort();
    await assert.rejects(
      () => makeProvider(upstream.url).transcribe({ audio: AUDIO, fileName: "a.wav", mimeType: "audio/wav", locale: "zh", signal: controller.signal }),
      (error) => error.code === "CLIENT_ABORTED" && error.status === 499,
    );
    assert.equal(upstream.state.connections, 0, "取消在先，不该再去连供应商");
  } finally { await upstream.close(); }
});

test("发送中取消：立即结束、连接归零，不再等供应商", async () => {
  const upstream = await startFakeDashScope({ script: "hold" });
  try {
    const controller = new AbortController();
    const pending = makeProvider(upstream.url).transcribe({ audio: AUDIO, fileName: "a.wav", mimeType: "audio/wav", locale: "zh", signal: controller.signal });
    await waitFor(() => upstream.state.receivedAppends > 0);
    const startedAt = Date.now();
    controller.abort();
    await assert.rejects(() => pending, (error) => error.code === "CLIENT_ABORTED");
    assert.ok(Date.now() - startedAt < 1000, "取消后应立刻返回，而不是等到超时");
    await waitFor(() => upstream.state.closed === 1 && upstream.state.sockets.size === 0);
  } finally { await upstream.close(); }
});

test("结果与取消同时发生：只结算一次，连接照样关闭", async () => {
  const upstream = await startFakeDashScope();
  try {
    const controller = new AbortController();
    const pending = makeProvider(upstream.url).transcribe({ audio: AUDIO, fileName: "a.wav", mimeType: "audio/wav", locale: "zh", signal: controller.signal });
    // 结果先到：以结果为准；随后的取消不产生第二次结算，也不留下未处理的拒绝
    const result = await pending;
    controller.abort();
    assert.equal(result.text, "合成识别文本");
    await waitFor(() => upstream.state.closed === 1 && upstream.state.sockets.size === 0);
  } finally { await upstream.close(); }
});

test("供应商超时：按时限结束并关闭连接", async () => {
  const upstream = await startFakeDashScope({ script: "hold" });
  try {
    const startedAt = Date.now();
    await assert.rejects(
      () => makeProvider(upstream.url).transcribe({ audio: AUDIO, fileName: "a.wav", mimeType: "audio/wav", locale: "zh", timeoutMs: 80 }),
      (error) => error.code === "UPSTREAM_TIMEOUT" && error.status === 504,
    );
    assert.ok(Date.now() - startedAt < 1500);
    await waitFor(() => upstream.state.closed === 1 && upstream.state.sockets.size === 0);
  } finally { await upstream.close(); }
});

test("供应商异常关闭：按上游不可用结束，不留悬挂的请求", async () => {
  const upstream = await startFakeDashScope({ script: "closeSilently" });
  try {
    await assert.rejects(
      () => makeProvider(upstream.url).transcribe({ audio: AUDIO, fileName: "a.wav", mimeType: "audio/wav", locale: "zh", timeoutMs: 3000 }),
      (error) => error.code === "MODEL_UNAVAILABLE" && error.status === 503,
    );
    await waitFor(() => upstream.state.sockets.size === 0);
  } finally { await upstream.close(); }
});

test("真实路由：客户端断开 → 取消信号传到供应商、额度预留释放、只结算一次", async () => {
  const database = createDatabase({ dbPath: ":memory:" });
  const observed = { signals: 0, aborted: 0, calls: 0 };
  const app = createApp({
    database,
    auth: { enforceAppAttest: false },
    limits: { asrRequestsPerMinute: 50, asrRequestsPerDay: 500, asrMaxBytes: 1024 * 1024 },
    asrProvider: {
      async transcribe(input) {
        observed.calls += 1;
        if (!input.signal) throw new Error("路由没有把客户端取消信号传给供应商");
        observed.signals += 1;
        return await new Promise((_, reject) => {
          input.signal.addEventListener("abort", () => {
            observed.aborted += 1;
            const error = new Error("aborted");
            error.code = "CLIENT_ABORTED";
            error.status = 499;
            reject(error);
          }, { once: true });
        });
      },
    },
  });
  const controller = new AbortController();
  const body = new FormData();
  body.set("audio", new Blob([AUDIO], { type: "audio/wav" }), "sample.wav");
  body.set("durationSeconds", "1");
  const responsePromise = app.request("/v1/asr/transcriptions", {
    method: "POST",
    headers: { "x-holo-device-id": "device-asr-cancel", "x-holo-quota-mode": "credits" },
    body,
    signal: controller.signal,
  });
  await waitFor(() => observed.calls === 1);
  await sleep(20); // 让预留先落下
  const reservedDuringFlight = database.db.prepare("SELECT COUNT(*) AS c FROM quota_action_ledger WHERE status = 'reserved'").get().c;
  assert.equal(reservedDuringFlight, 1, "识别进行中有一笔预留");
  controller.abort();
  await responsePromise.catch(() => {});
  await sleep(20);
  assert.equal(observed.aborted, 1, "供应商收到了取消");
  assert.equal(observed.calls, 1, "不重试、不重复调用");
  const after = database.db.prepare("SELECT COUNT(*) AS c FROM quota_action_ledger").get().c;
  assert.equal(after, 0, "客户端取消：预留释放，不扣额度");
});

// HTTP 非实时高精度路径（qwen3-asr-flash）：裸 PCM 自动补 WAV 头、contextHint 透传、enable_lid/enable_itn、取消与超时。
async function startFakeDashScopeHttp({ delayMs = 0, status = 200, transcript = "Holo 和 Typeless 合成转写" } = {}) {
  const received = [];
  const server = createServer((req, res) => {
    const chunks = [];
    req.on("data", (c) => chunks.push(c));
    req.on("end", () => {
      try {
        received.push(JSON.parse(Buffer.concat(chunks).toString("utf8")));
      } catch {
        received.push(null);
      }
      const send = () => {
        if (res.writableEnded) return;
        res.writeHead(status, { "content-type": "application/json" });
        if (status >= 400) {
          res.end(JSON.stringify({ message: "synthetic error" }));
        } else {
          res.end(JSON.stringify({
            output: {
              choices: [{
                message: { content: [{ text: transcript }] },
              }],
            },
          }));
        }
      };
      if (delayMs > 0) {
        const timer = setTimeout(send, delayMs);
        res.on("close", () => clearTimeout(timer));
      } else {
        send();
      }
    });
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  const { port } = server.address();
  return {
    url: `http://127.0.0.1:${port}/gen`,
    received,
    close: () => new Promise((resolve) => server.close(() => resolve())),
  };
}

test("HTTP 高精度 ASR：裸 PCM 自动补 WAV 头、透传 contextHint 与自动语种/ITN 参数", async () => {
  const upstream = await startFakeDashScopeHttp();
  try {
    const provider = createDashScopeAsrProvider({
      dashscopeApiKey: "synthetic-key",
      dashscopeHttpURL: upstream.url,
      model: "qwen3-asr-flash",
      sampleRate: 16000,
      language: "zh",
      autoLanguage: true,
      enableItn: true,
    });
    const result = await provider.transcribe({
      audio: AUDIO,
      fileName: "raw.wav",
      mimeType: "audio/wav",
      locale: "zh-CN",
      contextHint: "  Holo, Typeless  ",
    });
    assert.equal(result.text, "Holo 和 Typeless 合成转写");
    assert.equal(upstream.received.length, 1);
    const body = upstream.received[0];
    assert.equal(body.model, "qwen3-asr-flash");
    assert.deepEqual(body.parameters.asr_options, { enable_itn: true, enable_lid: true });
    assert.equal(body.input.messages[0].role, "system");
    assert.equal(body.input.messages[0].content[0].text, "Holo, Typeless");
    const dataUri = body.input.messages[1].content[0].audio;
    assert.ok(dataUri.startsWith("data:audio/wav;base64,"));
    const decoded = Buffer.from(dataUri.slice("data:audio/wav;base64,".length), "base64");
    assert.equal(decoded.subarray(0, 4).toString("ascii"), "RIFF");
    assert.equal(decoded.subarray(8, 12).toString("ascii"), "WAVE");
    assert.equal(decoded.byteLength, AUDIO.byteLength + 44);
  } finally {
    await upstream.close();
  }
});

test("HTTP 高精度 ASR：客户端取消与超时返回正确受控错误码", async () => {
  const upstream = await startFakeDashScopeHttp({ delayMs: 2500 });
  try {
    const provider = createDashScopeAsrProvider({
      dashscopeApiKey: "synthetic-key",
      dashscopeHttpURL: upstream.url,
      model: "qwen3-asr-flash",
      sampleRate: 16000,
      language: "zh",
    });
    const controller = new AbortController();
    const pending = provider.transcribe({
      audio: AUDIO,
      fileName: "a.wav",
      mimeType: "audio/wav",
      signal: controller.signal,
      timeoutMs: 5000,
    });
    setTimeout(() => controller.abort(), 30);
    await assert.rejects(() => pending, (error) => error.code === "CLIENT_ABORTED" && error.status === 499);

    await assert.rejects(
      () => provider.transcribe({ audio: AUDIO, fileName: "a.wav", mimeType: "audio/wav", timeoutMs: 60 }),
      (error) => error.code === "UPSTREAM_TIMEOUT" && error.status === 504,
    );
  } finally {
    await upstream.close();
  }
});

test("HTTP 高精度 ASR：上游 401/500 与空文本返回正确错误码", async () => {
  const authUpstream = await startFakeDashScopeHttp({ status: 401 });
  const emptyUpstream = await startFakeDashScopeHttp({ transcript: "   " });
  try {
    await assert.rejects(
      () => createDashScopeAsrProvider({
        dashscopeApiKey: "k",
        dashscopeHttpURL: authUpstream.url,
        model: "qwen3-asr-flash",
        sampleRate: 16000,
      }).transcribe({ audio: AUDIO, fileName: "a.wav", mimeType: "audio/wav" }),
      (error) => error.code === "UPSTREAM_AUTH_FAILED" && error.status === 503,
    );

    await assert.rejects(
      () => createDashScopeAsrProvider({
        dashscopeApiKey: "k",
        dashscopeHttpURL: emptyUpstream.url,
        model: "qwen3-asr-flash",
        sampleRate: 16000,
      }).transcribe({ audio: AUDIO, fileName: "a.wav", mimeType: "audio/wav" }),
      (error) => error.code === "EMPTY_TRANSCRIPT" && error.status === 422,
    );
  } finally {
    await authUpstream.close();
    await emptyUpstream.close();
  }
});
