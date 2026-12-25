import { test } from "node:test";
import assert from "node:assert/strict";
import { createDatabase } from "../src/db/database.js";
import { createApp } from "../src/app.js";
import { VALID_INSIGHT } from "./fixtures/cloudTaskTestKit.js";

const health = JSON.parse(VALID_INSIGHT);
Object.assign(health.cards[0], { moduleHint: "health", evidence: [{ id: "e1", label: "7 小时", sourceType: "healthSummary" }] });
const raw = JSON.stringify(health);
const legacy = raw.replace('"overview"', '"health"');
const delta = (content, finish_reason = "stop") => ({ choices: [{ delta: { content }, finish_reason }] });
const frame = (content, reason) => "data: " + JSON.stringify(delta(content, reason)) + "\r\n\r\n";
const done = "data: [DONE]\r\n\r\n";

async function setup(t, provider) {
  const database = createDatabase({ dbPath: ":memory:" });
  const app = createApp({
    database, auth: { enforceAppAttest: false },
    holoSessionService: { async verify() { return { internalDiagnostics: true }; } },
    routes: { insight: { provider: "fixture", model: "fixture-model", temperature: 0, maxTokens: 4096 } },
    providerOverrides: [["fixture", provider]],
  });
  const headers = { "content-type": "application/json", "x-holo-device-id": "insight-test-device", "x-holo-quota-mode": "credits" };
  const free = await app.request("/v1/subscription/acceptance", {
    method: "POST", headers: { ...headers, authorization: "Bearer test" }, body: JSON.stringify({ mode: "free" }),
  });
  assert.equal(free.status, 200);
  t.after(async () => { await new Promise(setImmediate); await app.shutdown(); database.db.close(); });
  return {
    send: (stream, kind = "notAvailable", signal) => app.request("/v1/ai/chat/completions", {
      method: "POST", headers, signal,
      body: JSON.stringify({ purpose: "insight", stream, usageActionId: "replay-test-1",
        messages: [{ role: "user", content: JSON.stringify({ periodType: "weekly", health: { dataAvailability: { kind } } }) }] }),
    }),
    ledger: () => database.db.prepare("SELECT status, cost FROM quota_action_ledger").all(),
  };
}

for (const stream of [true, false]) {
  const provider = (content) => ({
    async *stream() { yield delta(content); },
    async complete() { return { choices: [{ message: { content }, finish_reason: "stop" }] }; },
  });
  test("无健康素材不交付健康卡、不扣分 stream=" + stream, async t => {
    const h = await setup(t, provider(raw));
    const response = await h.send(stream);
    const text = await response.text();
    assert.doesNotMatch(text, /healthSummary|7 小时|\[DONE\]/);
    assert.match(text, /INVALID_INSIGHT_JSON/);
    assert.deepEqual(h.ledger(), []);
  });
  test("可用素材只交付兼容卡，重复动作只扣一次 stream=" + stream, async t => {
    const h = await setup(t, provider(legacy));
    for (let i = 0; i < 2; i++) {
      const response = await h.send(stream, "partiallyAvailable");
      const text = await response.text();
      assert.equal(response.status, 200);
      const content = stream ? JSON.parse(text.split("data: ")[1].split("\n")[0]).choices[0].delta.content
        : JSON.parse(text).choices[0].message.content;
      assert.equal(JSON.parse(content).cards[0].type, "overview");
      assert.equal(JSON.parse(content).cards[0].moduleHint, "health");
    }
    assert.deepEqual(h.ledger(), [{ status: "committed", cost: 2 }]);
  });
}

test("真实 SSE 跨块、跨行和尾部用量帧只交付一次", async t => {
  const data = frame(VALID_INSIGHT.slice(0, 15), null) + frame(VALID_INSIGHT.slice(15)) +
    'data: {"choices":[],"usage":{"prompt_tokens":23,"completion_tokens":11}}\n\n' + done;
  const h = await setup(t, { passesThroughSSE: true, async *stream() { for (const ch of data) yield ch; } });
  const text = await (await h.send(true)).text();
  assert.equal((text.match(/\[DONE\]/g) ?? []).length, 1);
  assert.equal((text.match(/"delta"/g) ?? []).length, 1);
  assert.deepEqual(h.ledger(), [{ status: "committed", cost: 2 }]);
});

for (const [name, chunks] of [
  ["无结束帧", [frame(VALID_INSIGHT)]],
  ["截断", [frame(VALID_INSIGHT, "length"), done]],
  ["坏帧", [frame(VALID_INSIGHT), "data: {bad}\n\n", done]],
  ["中断", [frame(VALID_INSIGHT), null]],
  ["不合法结构", [frame("{}"), done]],
]) {
  test("流式回放拒绝" + name, async t => {
    const h = await setup(t, { passesThroughSSE: true, async *stream() {
      for (const part of chunks) { if (!part) throw new Error("断开"); yield part; }
    } });
    const text = await (await h.send(true)).text();
    assert.match(text, /event: error/);
    assert.doesNotMatch(text, /平稳的一周|\[DONE\]/);
    assert.deepEqual(h.ledger(), []);
  });
}

test("回放客户端取消后上游中止，预留释放，迟到内容不交付", async t => {
  let stopped;
  const ended = new Promise(resolve => { stopped = resolve; });
  const h = await setup(t, { async *stream(request) {
    await new Promise(resolve => request.clientSignal.addEventListener("abort", resolve, { once: true }));
    stopped();
    yield delta(VALID_INSIGHT);
  } });
  const response = await h.send(true);
  await response.body.cancel();
  await ended;
  await new Promise(setImmediate);
  assert.deepEqual(h.ledger(), []);
});

test("健康素材可用时保留跨域卡型，拒绝缺卡型的健康证据", async t => {
  const card = JSON.parse(raw);
  card.cards[0].type = "cross_domain";
  const h = await setup(t, { async *stream() { yield delta(JSON.stringify(card)); } });
  const text = await (await h.send(true, "fullyAvailable")).text();
  assert.match(text, /cross_domain/);
  assert.deepEqual(h.ledger(), [{ status: "committed", cost: 2 }]);
  delete card.cards[0].type;
  const bad = await setup(t, { async *stream() { yield delta(JSON.stringify(card)); } });
  assert.match(await (await bad.send(true, "fullyAvailable")).text(), /event: error/);
  assert.deepEqual(bad.ledger(), []);
});
