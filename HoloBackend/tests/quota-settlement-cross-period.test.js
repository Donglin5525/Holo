import assert from "node:assert/strict";
import { test } from "node:test";

import { createApp } from "../src/app.js";
import { createDatabase } from "../src/db/database.js";
import { createQuotaActionLedgerStore } from "../src/usage/quotaActionLedgerStore.js";
import { quotaPeriodForDate } from "../src/usage/quotaPolicy.js";

// 2026-12-22 P1-02：同步请求的额度结算始终回到预留时的原主体、原池、原周期。
// 用注入时钟与隔离库测跨日 / 跨周 / 跨月；三条真实路由用假供应商。
// 不连接任何真实服务，不修改任何真实额度。

const BEFORE_MIDNIGHT = Date.parse("2026-12-31T15:59:59.000Z"); // 上海 12-31 23:59:59（跨日 + 跨月）
const AFTER_MIDNIGHT = BEFORE_MIDNIGHT + 2000;
const BEFORE_WEEK = Date.parse("2027-01-03T15:59:59.000Z");     // 上海 周日 23:59:59（跨周）
const AFTER_WEEK = BEFORE_WEEK + 2000;

function clockStore(startMs) {
  const { db } = createDatabase({ dbPath: ":memory:" });
  let clock = startMs;
  const store = createQuotaActionLedgerStore(db, { now: () => new Date(clock) });
  const rows = () => db.prepare("SELECT period_key, action_id, status, cost FROM quota_action_ledger ORDER BY period_key, action_id").all();
  return { db, store, rows, setNow: (ms) => { clock = ms; } };
}

const INPUT = { subjectId: "purchase:synthetic", tier: "plus", actionId: "cross-period", mode: "legacy" };

test("跨日：结算回到原周期——原周期 committed，新周期一笔都没有", () => {
  const world = clockStore(BEFORE_MIDNIGHT);
  const reservation = world.store.reserve({ ...INPUT, quotaType: "chat" });
  assert.equal(reservation.allowed, true);
  const originalPeriod = quotaPeriodForDate(new Date(BEFORE_MIDNIGHT), "day").periodKey;
  assert.equal(reservation.periodKey, originalPeriod);

  world.setNow(AFTER_MIDNIGHT);
  const outcome = world.store.commitChecked(reservation);
  assert.deepEqual({ status: outcome.status, committed: outcome.committed }, { status: "committed", committed: true });
  assert.deepEqual(world.rows(), [{ period_key: originalPeriod, action_id: "cross-period", status: "committed", cost: 1 }]);
  assert.equal(world.store.peek({ ...INPUT, quotaType: "chat" }).used, 0, "新周期余额不受影响");
});

test("跨月（积分池）：结算回到原周期；失败则原周期预留释放、新周期不留痕", () => {
  const world = clockStore(BEFORE_MIDNIGHT);
  const input = { ...INPUT, mode: "credits", quotaType: "chat" };
  const success = world.store.reserve(input);
  const failure = world.store.reserve({ ...input, actionId: "cross-period-fail" });
  const originalPeriod = quotaPeriodForDate(new Date(BEFORE_MIDNIGHT), "month").periodKey;
  assert.equal(success.periodKey, originalPeriod);

  world.setNow(AFTER_MIDNIGHT);
  assert.equal(world.store.commitChecked(success).status, "committed");
  assert.equal(world.store.releaseChecked(failure).status, "released");
  assert.deepEqual(world.rows().map((row) => [row.period_key, row.status]), [[originalPeriod, "committed"]]);
  assert.equal(world.store.peek({ ...input, quotaType: "credits" }).used, 0, "新月没有被扣");
});

test("跨周：周周期的池同样回到原周期", () => {
  const world = clockStore(BEFORE_WEEK);
  const reservation = world.store.reserve({ ...INPUT, tier: "free", quotaType: "memoryInsight" });
  const originalPeriod = quotaPeriodForDate(new Date(BEFORE_WEEK), "week").periodKey;
  const nextPeriod = quotaPeriodForDate(new Date(AFTER_WEEK), "week").periodKey;
  assert.notEqual(originalPeriod, nextPeriod, "测试时间点必须跨过周边界");
  assert.equal(reservation.periodKey, originalPeriod);

  world.setNow(AFTER_WEEK);
  assert.equal(world.store.commitChecked(reservation).status, "committed");
  assert.deepEqual(world.rows().map((row) => row.period_key), [originalPeriod]);
});

test("成功只结算一次：重复提交报 already_committed，不重复扣费", () => {
  const world = clockStore(BEFORE_MIDNIGHT);
  const reservation = world.store.reserve({ ...INPUT, quotaType: "chat" });
  assert.equal(world.store.commitChecked(reservation).status, "committed");
  world.setNow(AFTER_MIDNIGHT);
  const again = world.store.commitChecked(reservation);
  assert.deepEqual({ status: again.status, committed: again.committed }, { status: "already_committed", committed: false });
  assert.deepEqual(world.rows().map((row) => [row.status, row.cost]), [["committed", 1]], "只扣了一次");
  // 已提交之后再来的释放也不动它
  assert.equal(world.store.releaseChecked(reservation).status, "already_committed");
});

test("迟到的重复释放删不掉别人的预留：A 释放后 B 用同一动作号重新预留，A 再释放报 foreign", () => {
  const world = clockStore(BEFORE_MIDNIGHT);
  const first = world.store.reserve({ ...INPUT, quotaType: "chat" });
  assert.equal(world.store.releaseChecked(first).status, "released");

  const second = world.store.reserve({ ...INPUT, quotaType: "chat" });
  assert.equal(second.allowed, true);
  assert.notEqual(second.ownerToken, first.ownerToken, "每次预留有各自的归属标记");

  const late = world.store.releaseChecked(first);
  assert.equal(late.status, "foreign");
  assert.equal(world.rows().length, 1, "B 的预留还在");
  assert.equal(world.store.commitChecked(second).status, "committed", "B 照常结算");
});

test("预留过期被清理后再结算：报 absent，不补扣、不另起一笔", () => {
  const world = clockStore(BEFORE_MIDNIGHT);
  const reservation = world.store.reserve({ ...INPUT, quotaType: "chat" });
  // 过了预留保留期（15 分钟）后的新请求会顺手清掉过期预留
  world.setNow(BEFORE_MIDNIGHT + 16 * 60 * 1000);
  world.store.reserve({ ...INPUT, subjectId: "purchase:other", quotaType: "chat", actionId: "unrelated" });
  assert.deepEqual(world.rows().map((row) => row.action_id), ["unrelated"]);
  const outcome = world.store.commitChecked(reservation);
  assert.deepEqual({ status: outcome.status, committed: outcome.committed }, { status: "absent", committed: false });
  assert.equal(world.rows().length, 1, "没有在新周期另起一笔");
});

test("结算不带周期时拒绝执行：不允许按提交当时的时间猜周期", () => {
  const world = clockStore(BEFORE_MIDNIGHT);
  const reservation = world.store.reserve({ ...INPUT, quotaType: "chat" });
  const { periodKey, ...withoutPeriod } = reservation;
  assert.throws(() => world.store.commitChecked(withoutPeriod), /periodKey/);
  assert.throws(() => world.store.releaseChecked(withoutPeriod), /periodKey/);
});

// —— 真实路由 + 假供应商 + 注入时钟 ——

function routeApp(startMs, { provider, asrProvider, limits = {} } = {}) {
  const database = createDatabase({ dbPath: ":memory:" });
  let clock = startMs;
  const quotaStore = createQuotaActionLedgerStore(database.db, { now: () => new Date(clock) });
  database.db.prepare(`INSERT INTO subscription_acceptance_overrides (device_id, tier, updated_at) VALUES ('route-device', 'plus', CURRENT_TIMESTAMP)`).run();
  const app = createApp({
    database,
    quotaActionLedgerStore: quotaStore,
    auth: { enforceAppAttest: false },
    limits: { chatRequestsPerMinute: 1000, chatRequestsPerDay: 10000, asrRequestsPerMinute: 100, asrRequestsPerDay: 1000,
      asrMaxBytes: 1024 * 1024, ...limits },
    routes: {
      chat: { provider: "stub", model: "synthetic", temperature: 0, maxTokens: 64, requestLimits: { perMinute: 1000, perDay: 10000 } },
      vision_extraction: { provider: "stub", model: "synthetic", temperature: 0, maxTokens: 600, requestLimits: { perMinute: 1000, perDay: 10000 } },
    },
    providerOverrides: [["stub", provider]],
    ...(asrProvider ? { asrProvider } : {}),
  });
  return {
    app,
    setNow: (ms) => { clock = ms; },
    rows: () => database.db.prepare("SELECT period_key, status, cost FROM quota_action_ledger ORDER BY period_key").all(),
  };
}

test("路由（聊天）：跨日完成的成功请求结算到原周期；失败请求原周期预留释放", async () => {
  let calls = 0;
  const world = routeApp(BEFORE_MIDNIGHT, { provider: { async complete() { calls += 1; world.setNow(AFTER_MIDNIGHT); if (calls === 2) throw new Error("upstream failed");
    return { choices: [{ message: { role: "assistant", content: "ok" } }], usage: { prompt_tokens: 1, completion_tokens: 1 } }; } } });
  const send = (actionId) => world.app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: { "content-type": "application/json", "x-holo-device-id": "route-device", "x-holo-quota-mode": "legacy" },
    body: JSON.stringify({ messages: [{ role: "user", content: "合成请求" }], usageActionId: actionId }),
  });
  const originalPeriod = quotaPeriodForDate(new Date(BEFORE_MIDNIGHT), "day").periodKey;
  assert.equal((await send("route-success")).status, 200);
  world.setNow(BEFORE_MIDNIGHT);
  const failed = await send("route-failure");
  assert.equal(failed.status >= 500, true);
  assert.deepEqual(world.rows(), [{ period_key: originalPeriod, status: "committed", cost: 1 }], "只有原周期的一笔已提交；失败那笔已释放；新周期一笔都没有");
});

test("路由（语音）：跨月完成的识别结算到原周期", async () => {
  const world = routeApp(BEFORE_MIDNIGHT, { provider: { async complete() { throw new Error("unused"); } },
    asrProvider: { async transcribe() { world.setNow(AFTER_MIDNIGHT); return { text: "合成识别", provider: "stub", duration: 1, confidence: 1 }; } } });
  const body = new FormData();
  body.set("audio", new Blob([Buffer.alloc(4000)], { type: "audio/wav" }), "sample.wav");
  body.set("durationSeconds", "1");
  body.set("usageActionId", "asr-cross-month");
  const response = await world.app.request("/v1/asr/transcriptions", {
    method: "POST", headers: { "x-holo-device-id": "route-device", "x-holo-quota-mode": "credits" }, body,
  });
  assert.equal(response.status, 200);
  const originalPeriod = quotaPeriodForDate(new Date(BEFORE_MIDNIGHT), "month").periodKey;
  assert.deepEqual(world.rows().map((row) => [row.period_key, row.status]), [[originalPeriod, "committed"]]);
});

test("路由（识图）：跨月完成的识别结算到原周期，新月不被扣", async () => {
  const jpeg = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.alloc(2000, 1)]).toString("base64");
  const world = routeApp(BEFORE_MIDNIGHT, { provider: { async complete() { world.setNow(AFTER_MIDNIGHT);
    return { choices: [{ message: { role: "assistant", content: JSON.stringify({ imageType: "receipt", confidence: 0.9, paymentChannel: "alipay",
      transactions: [{ amount: 12.5, description: "合成商品", categoryHint: "餐饮" }] }) } }], usage: { prompt_tokens: 1, completion_tokens: 1 } }; } } });
  const response = await world.app.request("/v1/ai/vision/extract", {
    method: "POST",
    headers: { "content-type": "application/json", "x-holo-device-id": "route-device", "x-holo-quota-mode": "credits" },
    body: JSON.stringify({ images: [jpeg], usageActionId: "vision-cross-month" }),
  });
  assert.equal(response.status, 200, await response.text());
  const originalPeriod = quotaPeriodForDate(new Date(BEFORE_MIDNIGHT), "month").periodKey;
  assert.deepEqual(world.rows().map((row) => [row.period_key, row.status]), [[originalPeriod, "committed"]]);
});
