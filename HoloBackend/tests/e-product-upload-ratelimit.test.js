// E · 5.1 产品埋点上传限流（2026-12-21 后端深度排查与执行包）
//
// 线上：/v1/product/events 500 次 200、34 次 429（2 个设备、11 个不同分钟）。
// 这里用合成数据验证：
//   1) 429 的成因 = 客户端单轮冲刷最多 14 次请求（4 诊断 + 10 事件）> 服务端每分钟 10 次；
//   2) 埋点与崩溃诊断共用同一用途额度：埋点占满时诊断被推迟到下一分钟；
//   3) 修复后 429 带 Retry-After 与 resetAt/原因；限流阈值本身不变；
//   4) 客户端节奏（每滚动分钟 8 次）与服务端限额（10 次）之间留有余量，不再相撞。
import assert from "node:assert/strict";
import { test } from "node:test";

import { createApp } from "../src/app.js";
import { createDatabase } from "../src/db/database.js";
import { loadConfig } from "../src/config.js";

const DEVICE = "rate-probe-device";

function createAppWithDefaultLimits() {
  return createApp({
    database: createDatabase({ dbPath: ":memory:" }),
    auth: { enforceAppAttest: false },
    aiCallLogs: { enabled: false },
    runtimeEnvironment: "test",
    // 不覆盖 limits：使用生产默认值（每分钟 10、每天 500）
  });
}

function makeEvent(index) {
  return {
    id: `evt-${index}-${Math.random().toString(36).slice(2, 10)}`,
    name: "module_view",
    timestampMs: Date.now(),
    params: { module: "finance" },
    appVersion: "1.2.5",
    buildChannel: "release",
    sessionId: "1B6E1A0E-9F2C-4B2A-8E6D-3C1F0A2B9D77",
  };
}

function makeReport(index) {
  return {
    id: `rep-${index}-${Math.random().toString(36).slice(2, 10)}`,
    kind: "crash",
    timestampMs: Date.now() - 60_000,
    appVersion: "1.2.5",
    buildChannel: "release",
    deviceModel: "iPhone17,1",
    osVersion: "26.3",
    summary: { exceptionType: "1", signal: "11", appFrame: "Holo HoloHomeView.swift:88" },
    payload: JSON.stringify({ exceptionType: 1, callStackTree: { callStacks: [] } }),
  };
}

const postJson = (app, path, body) => app.request(path, {
  method: "POST",
  headers: { "content-type": "application/json", "x-holo-device-id": DEVICE },
  body: JSON.stringify(body),
});

test("成因复现：同一分钟内第 11 次起被 429（单轮冲刷 14 次 > 每分钟 10 次）", async () => {
  const app = createAppWithDefaultLimits();
  assert.equal(loadConfig().limits.productEventUploadsPerMinute, 10, "生产默认分钟限额");
  const statuses = [];
  for (let i = 0; i < 14; i += 1) {
    statuses.push((await postJson(app, "/v1/product/events", { events: [makeEvent(i)] })).status);
  }
  assert.deepEqual(statuses, [...Array(10).fill(200), 429, 429, 429, 429]);
});

test("429 响应带 Retry-After 响应头与 resetAt / reason（客户端可按服务端节奏退避）", async () => {
  const app = createAppWithDefaultLimits();
  for (let i = 0; i < 10; i += 1) await postJson(app, "/v1/product/events", { events: [makeEvent(i)] });
  const blocked = await postJson(app, "/v1/product/events", { events: [makeEvent(99)] });
  assert.equal(blocked.status, 429);
  const retryAfter = Number(blocked.headers.get("retry-after"));
  assert.ok(Number.isInteger(retryAfter) && retryAfter >= 1 && retryAfter <= 60, `Retry-After=${retryAfter}`);
  const { error } = await blocked.json();
  assert.equal(error.code, "RATE_LIMITED");
  assert.equal(error.reason, "minute_limit");
  assert.ok(Date.parse(error.resetAt) > Date.now() - 1_000, "resetAt 是未来时间");
});

test("埋点与崩溃诊断共用额度：埋点占满后诊断被推迟；诊断排在前面时不被埋点挤掉", async () => {
  const app = createAppWithDefaultLimits();
  // 先把额度用满，再传诊断 → 429（共用 product_events 用途）
  for (let i = 0; i < 10; i += 1) await postJson(app, "/v1/product/events", { events: [makeEvent(i)] });
  const lateDiagnostic = await postJson(app, "/v1/product/crash-reports", { reports: [makeReport(0)] });
  assert.equal(lateDiagnostic.status, 429);
  assert.ok(Number(lateDiagnostic.headers.get("retry-after")) >= 1);

  // 换一台设备：诊断先传（客户端每轮先补报诊断），再传埋点
  const other = "rate-probe-device-2";
  const post = (path, body) => app.request(path, {
    method: "POST",
    headers: { "content-type": "application/json", "x-holo-device-id": other },
    body: JSON.stringify(body),
  });
  for (let i = 0; i < 4; i += 1) assert.equal((await post("/v1/product/crash-reports", { reports: [makeReport(i)] })).status, 200);
  for (let i = 0; i < 6; i += 1) assert.equal((await post("/v1/product/events", { events: [makeEvent(i)] })).status, 200);
  // 第 11 次（无论哪一类）被限
  assert.equal((await post("/v1/product/events", { events: [makeEvent(50)] })).status, 429);
});

test("客户端节奏（每滚动分钟 8 次）与服务端限额（10 次）之间留有余量：模拟两次前台化不再相撞", async () => {
  const app = createAppWithDefaultLimits();
  // 模拟修复后的客户端：两次前台化、每次最多 14 次请求，但滚动一分钟预算 8 次
  let windowStart = Date.now();
  let sent = 0;
  const statuses = [];
  for (let round = 0; round < 2; round += 1) {
    for (let i = 0; i < 14; i += 1) {
      if (Date.now() - windowStart >= 60_000) { windowStart = Date.now(); sent = 0; }
      if (sent >= 8) break; // 预算用尽：本轮停止，数据保留
      sent += 1;
      const path = i < 4 ? "/v1/product/crash-reports" : "/v1/product/events";
      statuses.push((await postJson(app, path, i < 4 ? { reports: [makeReport(i)] } : { events: [makeEvent(i)] })).status);
    }
  }
  assert.equal(statuses.length, 8, "两次前台化合计只发预算内的 8 次");
  assert.ok(statuses.every((status) => status === 200), "全部成功，没有 429");
});

test("日限额：第 501 次起 429，reason=daily_limit，Retry-After 指向次日", async () => {
  const app = createApp({
    database: createDatabase({ dbPath: ":memory:" }),
    auth: { enforceAppAttest: false },
    aiCallLogs: { enabled: false },
    runtimeEnvironment: "test",
    limits: { productEventUploadsPerMinute: 1_000, productEventUploadsPerDay: 3 },
  });
  for (let i = 0; i < 3; i += 1) assert.equal((await postJson(app, "/v1/product/events", { events: [makeEvent(i)] })).status, 200);
  const blocked = await postJson(app, "/v1/product/events", { events: [makeEvent(9)] });
  assert.equal(blocked.status, 429);
  const { error } = await blocked.json();
  assert.equal(error.reason, "daily_limit");
  assert.ok(Number(blocked.headers.get("retry-after")) > 60, "日限额的 Retry-After 远大于一分钟");
});

test("幂等去重：同一事件重发不重复入库（429 后客户端重传不会造成重复计数）", async () => {
  const database = createDatabase({ dbPath: ":memory:" });
  const app = createApp({
    database, auth: { enforceAppAttest: false }, aiCallLogs: { enabled: false }, runtimeEnvironment: "test",
    limits: { productEventUploadsPerMinute: 100, productEventUploadsPerDay: 10_000 },
  });
  const event = makeEvent(1);
  await postJson(app, "/v1/product/events", { events: [event] });
  const again = await postJson(app, "/v1/product/events", { events: [event] });
  assert.equal((await again.json()).accepted, 0, "重发不新增");
  assert.equal(database.db.prepare("SELECT COUNT(*) AS n FROM product_events WHERE device_id = ?").get(DEVICE).n, 1);
});
