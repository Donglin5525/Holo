// 官网埋点与下载来源归因测试（2026-11-30）。
// 真源：src/web/webAnalytics.js + src/app.js 的 /v1/web/hit 路由与
// /v1/auth/device/session 归因挂点。改动任一端须同步本文件。
import { describe, test } from "node:test";
import assert from "node:assert/strict";

import { createApp } from "../src/app.js";
import { createDatabase } from "../src/db/database.js";
import { createWebAnalyticsStore } from "../src/web/webAnalytics.js";

function createTestApp(overrides = {}) {
  return createApp({
    database: createDatabase({ dbPath: ":memory:" }),
    auth: { enforceAppAttest: false, enforceDeviceSession: false },
    runtimeEnvironment: "test",
    ...overrides,
  });
}

async function postHit(app, body, headers = {}) {
  const res = await app.request("/v1/web/hit", {
    method: "POST",
    headers: { "content-type": "application/json", ...headers },
    body: JSON.stringify(body),
  });
  return { status: res.status, body: await res.json() };
}

describe("POST /v1/web/hit", () => {
  test("记录 download 点击并回 CORS 头", async () => {
    const app = createTestApp();
    const { status, body } = await postHit(app, { kind: "download", path: "/" }, {
      origin: "https://holoapp.cn",
      "user-agent": "Mozilla/5.0 (iPhone)",
      "x-forwarded-for": "1.2.3.4, 10.0.0.1",
    });
    assert.equal(status, 200);
    assert.deepEqual(body, { ok: true });
    const res = await app.request("/v1/web/hit", {
      method: "POST",
      headers: { "content-type": "application/json", origin: "https://holoapp.cn" },
      body: JSON.stringify({ kind: "view", path: "/" }),
    });
    assert.equal(res.headers.get("access-control-allow-origin"), "https://holoapp.cn");
  });

  test("kind 非法返回 400；超大 body 返回 413", async () => {
    const app = createTestApp();
    assert.equal((await postHit(app, { kind: "scroll" })).status, 400);
    const big = await app.request("/v1/web/hit", {
      method: "POST",
      headers: { "content-type": "application/json", "content-length": "99999" },
      body: JSON.stringify({ kind: "view" }),
    });
    assert.equal(big.status, 413);
  });
});

describe("webAnalytics.recordHit", () => {
  test("view 同 IP 同路径 10 分钟内去重，不同路径不去重", () => {
    const store = createWebAnalyticsStore(createDatabase({ dbPath: ":memory:" }).db);
    assert.equal(store.recordHit({ kind: "view", path: "/", ip: "1.2.3.4" }), true);
    assert.equal(store.recordHit({ kind: "view", path: "/", ip: "1.2.3.4" }), false);
    assert.equal(store.recordHit({ kind: "view", path: "/support", ip: "1.2.3.4" }), true);
    assert.equal(store.recordHit({ kind: "download", path: "/", ip: "1.2.3.4" }), true);
    assert.equal(store.recordHit({ kind: "download", path: "/", ip: "1.2.3.4" }), true);
  });
});

describe("attributeDevice 下载来源归因", () => {
  test("同 IP 时间窗内点过下载 → 新设备标记 web；重复签到不重判", () => {
    const db = createDatabase({ dbPath: ":memory:" }).db;
    const store = createWebAnalyticsStore(db, { windowHours: 24 });
    store.recordHit({ kind: "download", path: "/", ip: "1.2.3.4" });
    assert.equal(store.attributeDevice("device-A", "1.2.3.4"), "web");
    // 会话续期：同一设备再签不再判定
    assert.equal(store.attributeDevice("device-A", "1.2.3.4"), null);
    // 另一台同 IP 设备（同 NAT 的其他人）也会命中——模糊匹配的已知取舍
    assert.equal(store.attributeDevice("device-B", "1.2.3.4"), "web");
    // 无点击记录的 IP → unknown
    assert.equal(store.attributeDevice("device-C", "9.9.9.9"), "unknown");
    const rows = db.prepare("SELECT device_id, install_source FROM install_attribution ORDER BY device_id").all();
    assert.deepEqual(rows, [
      { device_id: "device-A", install_source: "web" },
      { device_id: "device-B", install_source: "web" },
      { device_id: "device-C", install_source: "unknown" },
    ]);
  });

  test("超出时间窗的下载点击不归因", () => {
    const db = createDatabase({ dbPath: ":memory:" }).db;
    const store = createWebAnalyticsStore(db, { windowHours: 24 });
    // 手工插入一条 25 小时前的下载点击
    db.prepare("INSERT INTO web_hits (kind, path, ip, created_at) VALUES ('download', '/', '1.2.3.4', datetime('now', '-25 hours'))").run();
    assert.equal(store.attributeDevice("device-A", "1.2.3.4"), "unknown");
  });

  test("设备会话签发触发归因（app.js 挂点）", async () => {
    const db = createDatabase({ dbPath: ":memory:" }).db;
    const store = createWebAnalyticsStore(db, { windowHours: 24 });
    // 会话服务本身已被 device-session.test.js 覆盖，这里用桩聚焦归因挂点
    const fakeDeviceSession = {
      async issueSession() { return "fake-token"; },
      async verifySession() { return { expiresAt: 0 }; },
    };
    const app = createTestApp({ webAnalytics: store, deviceSessionService: fakeDeviceSession });
    await postHit(app, { kind: "download", path: "/" }, { "x-forwarded-for": "5.6.7.8" });
    const deviceId = "11111111-1111-4111-8111-111111111111";
    const res = await app.request("/v1/auth/device/session", {
      method: "POST",
      headers: { "content-type": "application/json", "x-forwarded-for": "5.6.7.8" },
      body: JSON.stringify({ deviceId, debug: true }),
    });
    assert.equal(res.status, 200);
    const row = db.prepare("SELECT install_source FROM install_attribution WHERE device_id = ?").get(deviceId);
    assert.equal(row?.install_source, "web");
  });
});

describe("summary 报表", () => {
  test("按日聚合访问/点击/来源，爬虫 UA 被滤掉", () => {
    const db = createDatabase({ dbPath: ":memory:" }).db;
    const store = createWebAnalyticsStore(db);
    store.recordHit({ kind: "view", path: "/", ip: "1.1.1.1", referrer: "https://www.baidu.com/", userAgent: "Mozilla/5.0" });
    store.recordHit({ kind: "view", path: "/", ip: "2.2.2.2", referrer: "", userAgent: "Baiduspider" });
    store.recordHit({ kind: "view", path: "/", ip: "3.3.3.3", referrer: "", userAgent: "Mozilla/5.0" });
    store.recordHit({ kind: "download", path: "/", ip: "1.1.1.1", userAgent: "Mozilla/5.0" });
    store.attributeDevice("device-A", "1.1.1.1");
    const s = store.summary();
    const today = new Date(Date.now() + 8 * 3600000).toISOString().slice(0, 10);
    assert.deepEqual(s.dailyViews, [{ day: today, views: 2 }]);
    assert.deepEqual(s.downloads, [{ day: today, clicks: 1 }]);
    assert.ok(s.referrers.some((r) => r.referrer.includes("baidu")));
    assert.deepEqual(s.installs, [{ install_source: "web", devices: 1 }]);
  });
});

test("官网透传来源和活动，非法参数不入库", async () => {
  const db = createDatabase({ dbPath: ":memory:" }).db;
  const app = createTestApp({ webAnalytics: createWebAnalyticsStore(db) });
  for (const campaign of ["retention_01", "not-a-code?content=private"]) {
    await postHit(app, { kind: "download", path: "/", campaign, trafficSource: "ios" });
  }
  assert.deepEqual(db.prepare("SELECT campaign, traffic_source FROM web_hits ORDER BY id").all(), [
    { campaign: "retention_01", traffic_source: "ios" }, { campaign: null, traffic_source: "ios" },
  ]);
});

test("官网按北京时间跨日，过滤手机爬虫网段与伪装浏览器的下载", () => {
  const db = createDatabase({ dbPath: ":memory:" }).db;
  const store = createWebAnalyticsStore(db);
  for (const [ip, userAgent] of [["111.0.49.12", "iPhone"], ["::ffff:106.8.1.4", "iPad"],
    ["192.0.2.10", "HeadlessChrome"], ["111.0.50.1", "iPhone"]]) {
    for (const kind of ["view", "download"]) store.recordHit({ kind, path: "/", ip, userAgent });
    assert.equal(store.attributeDevice(ip, ip), ip === "111.0.50.1" ? "web" : "unknown");
  }
  db.exec("UPDATE web_hits SET created_at='2026-12-14 16:00:00'; UPDATE install_attribution SET first_seen_at='2026-12-14 15:59:59'");
  const report = store.summary();
  assert.deepEqual(report.dailyViews, [{ day: "2026-12-15", views: 1 }]);
  assert.deepEqual(report.downloads, [{ day: "2026-12-15", clicks: 1 }]);
  assert.deepEqual(report.webInstalls, [{ day: "2026-12-14", devices: 1 }]);
  db.close();
});
