import assert from "node:assert/strict";
import { test } from "node:test";

import { createApp } from "../src/app.js";
import { createDatabase } from "../src/db/database.js";
import { createLogRetentionSweeper, deleteExpiredRows } from "../src/db/logRetention.js";

// 2026-12-22 P2-10：数据保留不能只靠「启动时清一次」或「来新数据时顺手清」。
// 长期运行、低流量时过期行也要按周期清掉；业务账本与订阅不在通用清理范围内。

const DAY = 24 * 3600 * 1000;
const NOW = Date.parse("2026-12-22T10:00:00.000Z");

test("应用挂载的周期清理覆盖事件、崩溃、Agent 遥测与后台成本表；业务账本与订阅不在其中", () => {
  const database = createDatabase({ dbPath: ":memory:" });
  const app = createApp({ database, auth: { enforceAppAttest: false } });
  const tables = app.logRetention.stats?.().deleted ? Object.keys(app.logRetention.stats().deleted) : [];
  assert.deepEqual(tables.sort(), [
    "agent_telemetry_events", "ai_call_logs", "background_cost_calls", "business_events", "crash_reports", "product_events", "request_logs",
  ]);
  for (const kept of ["quota_action_ledger", "subscription_entitlements", "subscription_chain_states", "user_feedback", "content_reports"]) {
    assert.equal(tables.includes(kept), false, `${kept} 属于业务记录，不套通用日志保留期`);
  }
  app.shutdown?.();
});

test("毫秒时间列：列名不以 _ms 结尾时用 unit 声明，边界行保留、过期行删除", async () => {
  const database = createDatabase({ dbPath: ":memory:" });
  // 后台成本表由成本护栏在应用创建时建出
  const owner = createApp({ database, auth: { enforceAppAttest: false } });
  const db = database.db;
  const insert = db.prepare("INSERT INTO background_cost_calls (id, subject, day, month, purpose, reserved_micro, charged_micro, created_at) VALUES (?, 's', 'd', 'm', 'p', 10, NULL, ?)");
  insert.run("expired", NOW - 91 * DAY);
  insert.run("boundary", NOW - 90 * DAY);
  insert.run("fresh", NOW - 89 * DAY);

  const deleted = await deleteExpiredRows(db, {
    table: "background_cost_calls", column: "created_at", unit: "ms", retentionDays: 90, now: () => NOW,
  });
  assert.equal(deleted, 1, "只有早于截止时刻的行被删；正好落在临界值的行保留");
  assert.deepEqual(db.prepare("SELECT id FROM background_cost_calls ORDER BY id").all().map((row) => row.id), ["boundary", "fresh"]);

  // 不声明 unit：发现列里是毫秒整数就拒绝执行（否则整数永远小于文本日期，整张表都会被删）
  await assert.rejects(
    () => deleteExpiredRows(db, { table: "background_cost_calls", column: "created_at", retentionDays: 90, now: () => NOW }),
    /require unit: "ms"/,
  );
  assert.equal(db.prepare("SELECT COUNT(*) AS c FROM background_cost_calls").get().c, 2, "拒绝执行时一行都不动");
  owner.shutdown?.();
});

test("低流量下的周期清理：没有新请求也会清掉过期的产品事件与遥测", async () => {
  const { db } = createDatabase({ dbPath: ":memory:" });
  const event = db.prepare("INSERT INTO product_events (id, device_id, name, timestamp_ms, received_at_ms) VALUES (?, 'd', 'e', ?, ?)");
  event.run("expired", NOW - 181 * DAY, NOW - 181 * DAY);
  event.run("fresh", NOW - 179 * DAY, NOW - 179 * DAY);
  const telemetry = db.prepare("INSERT INTO agent_telemetry_events (id, device_id, name, timestamp_ms, received_at_ms) VALUES (?, 'd', 'k', ?, ?)");
  telemetry.run("expired", NOW - 15 * DAY, NOW - 15 * DAY);

  let clock = NOW;
  const sweeper = createLogRetentionSweeper(db, {
    now: () => new Date(clock),
    intervalMs: 1000,
    targets: [
      { table: "product_events", column: "received_at_ms", retentionDays: 180 },
      { table: "agent_telemetry_events", column: "received_at_ms", retentionDays: 14 },
    ],
  });
  const report = await sweeper.runNow();
  assert.deepEqual(report.deleted, { product_events: 1, agent_telemetry_events: 1 });
  assert.equal(report.failures, 0);
  assert.equal(db.prepare("SELECT COUNT(*) AS c FROM product_events").get().c, 1);
  sweeper.stop();
});
