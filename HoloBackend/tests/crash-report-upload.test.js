import assert from "node:assert/strict";
import { test } from "node:test";

import { createApp } from "../src/app.js";
import { createDatabase } from "../src/db/database.js";
import { createCrashReportStore } from "../src/product/crashReportStore.js";

function createTestApp(overrides = {}) {
  return createApp({
    database: createDatabase({ dbPath: ":memory:" }),
    auth: { enforceAppAttest: false },
    limits: {
      productEventUploadsPerMinute: 100,
      productEventUploadsPerDay: 10_000,
    },
    aiCallLogs: { enabled: false },
    runtimeEnvironment: "test",
    ...overrides,
  });
}

function sendReports(app, reports, deviceId = "device-a", headers = {}) {
  return app.request("/v1/product/crash-reports", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-holo-device-id": deviceId,
      ...headers,
    },
    body: JSON.stringify({ reports }),
  });
}

function makeReport(overrides = {}) {
  return {
    id: `crash-1700000000000-5`,
    kind: "crash",
    timestampMs: 1_700_000_000_000,
    appVersion: "1.2.1",
    buildChannel: "release",
    deviceModel: "iPhone17,1",
    osVersion: "26.1.0",
    summary: { exceptionType: "1", signal: "11", appFrame: "Holo HoloHomeView.swift:88" },
    payload: JSON.stringify({ exceptionType: 1, callStackTree: { callStacks: [] } }),
    ...overrides,
  };
}

test("崩溃报告批量上报落库并返回新增条数（响应形状 {ok, accepted}）", async () => {
  const database = createDatabase({ dbPath: ":memory:" });
  const store = createCrashReportStore(database.db);
  const app = createTestApp({ crashReportStore: store });

  const response = await sendReports(app, [
    makeReport(),
    makeReport({ id: "hang-1700000001000-4200", kind: "hang", payload: null }),
  ]);
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { ok: true, accepted: 2 });
  assert.equal(store.count(), 2);

  const rows = store.listRecent(10);
  const crash = rows.find((row) => row.kind === "crash");
  assert.equal(crash.device_id, "device-a");
  assert.equal(crash.app_version, "1.2.1");
  assert.equal(crash.device_model, "iPhone17,1");
  assert.equal(crash.os_version, "26.1.0");
  assert.equal(JSON.parse(crash.summary).signal, "11");
  assert.equal(JSON.parse(crash.payload).exceptionType, 1);
  const hang = rows.find((row) => row.kind === "hang");
  assert.equal(hang.payload, null);
});

test("同一报告 id 重发幂等去重（上报失败重试不产生重复行）", async () => {
  const database = createDatabase({ dbPath: ":memory:" });
  const store = createCrashReportStore(database.db);
  const app = createTestApp({ crashReportStore: store });

  await sendReports(app, [makeReport()]);
  const retry = await sendReports(app, [makeReport()]);
  assert.deepEqual(await retry.json(), { ok: true, accepted: 0 });
  assert.equal(store.count(), 1);
});

test("非法请求拒绝 400：空数组、超 10 份、未知类型、缺 id、非法时间、原文非 JSON", async () => {
  const app = createTestApp();
  assert.equal((await sendReports(app, [])).status, 400);
  assert.equal((await sendReports(app, Array.from({ length: 11 }, () => makeReport()))).status, 400);
  assert.equal((await sendReports(app, [makeReport({ kind: "watchdog" })])).status, 400);
  assert.equal((await sendReports(app, [makeReport({ id: "" })])).status, 400);
  assert.equal((await sendReports(app, [makeReport({ timestampMs: "abc" })])).status, 400);
  assert.equal((await sendReports(app, [makeReport({ payload: "{not json" })])).status, 400);
  assert.equal((await sendReports(app, [makeReport({ summary: ["a"] })])).status, 400);
});

test("字段截断、非法渠道置空、超限原文丢弃只留摘要", async () => {
  const database = createDatabase({ dbPath: ":memory:" });
  const store = createCrashReportStore(database.db);
  const app = createTestApp({ crashReportStore: store });

  const response = await sendReports(app, [makeReport({
    appVersion: "x".repeat(40),
    buildChannel: "beta",
    deviceModel: "m".repeat(80),
    osVersion: "o".repeat(80),
    summary: { terminationReason: "r".repeat(500) },
    payload: JSON.stringify({ pad: "p".repeat(520 * 1024) }),
  })]);
  assert.equal(response.status, 200);
  const row = store.listRecent(1)[0];
  assert.equal(row.app_version, "x".repeat(32));
  assert.equal(row.build_channel, null);
  assert.equal(row.device_model, "m".repeat(64));
  assert.equal(row.os_version, "o".repeat(64));
  assert.equal(JSON.parse(row.summary).terminationReason, "r".repeat(400));
  assert.equal(row.payload, null);
});

test("请求体超限拒绝 413", async () => {
  const app = createTestApp();
  const response = await sendReports(app, [makeReport()], "device-a", { "content-length": String(4 * 1024 * 1024) });
  assert.equal(response.status, 413);
});

test("与产品埋点共用设备限流：超每分钟额度返回 429（客户端保留待重试）", async () => {
  const app = createTestApp({ limits: { productEventUploadsPerMinute: 1, productEventUploadsPerDay: 10_000 } });
  assert.equal((await sendReports(app, [makeReport()])).status, 200);
  assert.equal((await sendReports(app, [makeReport({ id: "crash-2" })])).status, 429);
});

test("总开关关闭：返回 {ok, accepted: 0, disabled: true} 且不落库（不发版关停）", async () => {
  const database = createDatabase({ dbPath: ":memory:" });
  const store = createCrashReportStore(database.db);
  const app = createTestApp({ crashReportStore: store, productAnalytics: { enabled: false } });

  const response = await sendReports(app, [makeReport()]);
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { ok: true, accepted: 0, disabled: true });
  assert.equal(store.count(), 0);
});

test("存储层直接写入：缺可选字段时各列落空值（原文超限被端点丢弃后的形态）", () => {
  const database = createDatabase({ dbPath: ":memory:" });
  const store = createCrashReportStore(database.db);
  assert.equal(store.insertBatch("device-a", [
    { id: "crash-1", kind: "crash", timestampMs: 1_700_000_000_000 },
  ], 1), 1);
  const row = store.listRecent(1)[0];
  assert.equal(row.app_version, null);
  assert.equal(row.build_channel, null);
  assert.equal(row.device_model, null);
  assert.equal(row.os_version, null);
  assert.equal(row.summary, null);
  assert.equal(row.payload, null);
});
