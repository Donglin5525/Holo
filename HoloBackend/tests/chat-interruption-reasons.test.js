import assert from "node:assert/strict";
import { test } from "node:test";

import { createApp } from "../src/app.js";
import { createDatabase } from "../src/db/database.js";
import { computeBusinessMetrics } from "../src/observability/businessEvents.js";

// 2026-12-22 P2-08：聊天中断原因由客户端上报、服务端按原因汇总，
// 与模型调用日志里的 CLIENT_ABORTED 对照，回答「断开是谁断的」。

const HOUR = 3600 * 1000;
const NOW = Date.parse("2026-12-22T10:00:00.000Z");

test("上报：ai_chat_interrupted 进白名单，参数只收受控原因与是否已收到内容", async () => {
  const database = createDatabase({ dbPath: ":memory:" });
  const app = createApp({
    database,
    auth: { enforceAppAttest: false },
    limits: { productEventUploadsPerMinute: 50, productEventUploadsPerDay: 500 },
  });
  const response = await app.request("/v1/product/events", {
    method: "POST",
    headers: { "content-type": "application/json", "x-holo-device-id": "device-chat" },
    body: JSON.stringify({
      events: [{ id: "11111111-1111-4111-8111-111111111111", name: "ai_chat_interrupted",
        timestampMs: NOW - 1000, params: { reason: "user_stop", received: "true" }, appVersion: "1.2.5" }],
    }),
  });
  assert.equal(response.status, 200, await response.text());
  const stored = database.db.prepare("SELECT params FROM product_events WHERE name = 'ai_chat_interrupted'").get();
  assert.deepEqual(JSON.parse(stored.params), { reason: "user_stop", received: "true" });
});

test("指标：按原因汇总中断次数、是否已收到内容，并给出主动中断占比", () => {
  const database = createDatabase({ dbPath: ":memory:" });
  const insert = database.db.prepare("INSERT INTO product_events (id, device_id, name, timestamp_ms, params, received_at_ms) VALUES (?, ?, 'ai_chat_interrupted', ?, ?, ?)");
  const add = (index, reason, received) => insert.run(`event-${index}`, `device-${index}`, NOW - index * 60 * 1000, JSON.stringify({ reason, received: String(received) }), NOW);
  let index = 0;
  for (; index < 5; index += 1) add(index, "user_stop", index % 2 === 0);
  for (; index < 8; index += 1) add(index, "superseded", true);
  for (; index < 12; index += 1) add(index, "client_timeout", false);
  add(index += 1, "network", false);
  add(index += 1, "quota", false);
  // 窗口外的一条不计入
  insert.run("old", "device-old", NOW - 3 * HOUR, JSON.stringify({ reason: "user_stop", received: "false" }), NOW);

  const report = computeBusinessMetrics(database.db, { nowMs: NOW, sinceMs: NOW - HOUR }).chatInterruptions;
  assert.equal(report.total, 14);
  assert.deepEqual(report.byReason, {
    user_stop: { count: 5, withContent: 3 },
    superseded: { count: 3, withContent: 3 },
    client_timeout: { count: 4, withContent: 0 },
    network: { count: 1, withContent: 0 },
    quota: { count: 1, withContent: 0 },
  });
  assert.equal(report.withContent, 6);
  assert.equal(report.userInitiatedRate, Number((8 / 14).toFixed(4)));
  assert.equal(report.smallSample, true, "样本不足 20：先看绝对数");
});

test("指标：参数损坏或原因不合法时按 unknown 计，不抛出；没有样本时比率给 null", () => {
  const database = createDatabase({ dbPath: ":memory:" });
  const insert = database.db.prepare("INSERT INTO product_events (id, device_id, name, timestamp_ms, params, received_at_ms) VALUES (?, ?, 'ai_chat_interrupted', ?, ?, ?)");
  insert.run("broken", "device-a", NOW - 1000, "{not json", NOW);
  insert.run("weird", "device-b", NOW - 1000, JSON.stringify({ reason: "<script>", received: "true" }), NOW);
  const report = computeBusinessMetrics(database.db, { nowMs: NOW, sinceMs: NOW - HOUR }).chatInterruptions;
  assert.deepEqual(report.byReason, { unknown: { count: 2, withContent: 1 } }, "原因不合法归 unknown；是否收到内容照常统计");
  assert.equal(report.userInitiatedRate, 0);

  const empty = createDatabase({ dbPath: ":memory:" });
  const none = computeBusinessMetrics(empty.db, { nowMs: NOW, sinceMs: NOW - HOUR }).chatInterruptions;
  assert.deepEqual({ total: none.total, rate: none.userInitiatedRate, byReason: none.byReason }, { total: 0, rate: null, byReason: {} });
});
