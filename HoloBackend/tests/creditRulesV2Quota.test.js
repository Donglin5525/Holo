import assert from "node:assert/strict";
import { test } from "node:test";

import { createApp } from "../src/app.js";
import { createDatabase } from "../src/db/database.js";
import { CREDIT_RULES_V2 } from "../src/usage/quotaPolicy.js";
import { createQuotaActionLedgerStore } from "../src/usage/quotaActionLedgerStore.js";

// 积分规则 v2 账本（2026-12-22《Holo积分与触顶体验产品方案》§1/§2/§6.1/§8）。
// v2 默认关闭，按稳定主体开启；这里直接让账本对测试主体开启 v2。

const MINUTE = 60 * 1000;
const DAY = 24 * 60 * 60 * 1000;
const GRANT = CREDIT_RULES_V2.firstCapGrant;

function createStore({ v2 = true, start = "2026-12-22T10:00:00+08:00", reservationTtlMs = 15 * MINUTE } = {}) {
  const clock = { now: Date.parse(start) };
  const database = createDatabase({ dbPath: ":memory:" });
  const store = createQuotaActionLedgerStore(database.db, {
    now: () => new Date(clock.now),
    reservationTtlMs,
    rulesFor: v2 ? () => CREDIT_RULES_V2 : () => null,
  });
  return { clock, db: database.db, store };
}

const FREE = { subjectId: "purchase:v2-free", tier: "free", mode: "credits" };
const PLUS = { subjectId: "purchase:v2-plus", tier: "plus", mode: "credits" };

function balance(store, identity = FREE) {
  return store.peek({ ...identity, quotaType: "credits" });
}

/** 按标价 1 分的动作把月额度花到只剩 remaining（不跨池、不触发保护） */
function spendMonthlyTo(store, identity, remaining) {
  let current = balance(store, identity).remaining;
  for (let index = 0; current > remaining; index += 1) {
    const reservation = store.reserve({ ...identity, quotaType: "naturalLanguageFinance", actionId: `drain-${index}` });
    assert.equal(reservation.allowed, true);
    assert.equal(store.commitChecked(reservation).committed, true);
    current = balance(store, identity).remaining;
  }
  assert.equal(current, remaining);
}

function committedSum(db, subjectId, periodKey) {
  return db.prepare(
    `SELECT COALESCE(SUM(cost), 0) AS total FROM quota_action_ledger
     WHERE subject_id = ? AND period_key = ? AND status = 'committed'`,
  ).get(subjectId, periodKey).total;
}

test("v2：免费月额度 100，截图记账 2 分/次", () => {
  const { store } = createStore();
  const status = balance(store);
  assert.equal(status.limit, 100);
  assert.equal(status.rulesVersion, 2);
  assert.equal(store.peek({ ...FREE, quotaType: "receiptBooking" }).limit, 50);
  const reservation = store.reserve({ ...FREE, quotaType: "receiptBooking", actionId: "book-1" });
  assert.equal(reservation.cost, 2);
});

test("v2 最后一笔保护：余 1 分做 40 分分析，做完只扣 1，首次赠 60 体验积分", () => {
  const { store, clock } = createStore();
  spendMonthlyTo(store, FREE, 1);

  const reservation = store.reserve({ ...FREE, quotaType: "deepAnalysis", actionId: "deep-1" });
  assert.equal(reservation.allowed, true);
  assert.equal(reservation.cost, 1);
  assert.equal(reservation.listPrice, 40);
  assert.equal(reservation.waived, 39);

  const outcome = store.commitChecked(reservation);
  assert.equal(outcome.committed, true);
  assert.equal(outcome.charged, 1);
  assert.equal(outcome.grant.issued, true);
  assert.equal(outcome.grant.amount, GRANT.amount);
  assert.equal(outcome.grant.expiresAt, new Date(clock.now + GRANT.ttlMs).toISOString());

  const after = balance(store);
  assert.equal(after.remaining, 0, "月额度归零");
  assert.equal(after.trial.limit, GRANT.amount);
  assert.equal(after.trial.available, GRANT.amount);
  assert.equal(after.totalAvailable, GRANT.amount);
});

test("v2 余 2 / 5 分：截图记账恰好用完、深度分析跨额，都能做完", () => {
  for (const [remaining, quotaType, expectedCost] of [
    [2, "receiptBooking", 2],
    [5, "deepAnalysis", 5],
  ]) {
    const { store } = createStore();
    spendMonthlyTo(store, FREE, remaining);
    const reservation = store.reserve({ ...FREE, quotaType, actionId: "last" });
    assert.equal(reservation.allowed, true);
    assert.equal(reservation.cost, expectedCost);
    assert.equal(store.commitChecked(reservation).grant.issued, true);
    assert.equal(balance(store).totalAvailable, GRANT.amount);
  }
});

test("v2 体验积分先用完才拒绝；跨月恢复 100 且不再赠", () => {
  const { store, clock } = createStore();
  spendMonthlyTo(store, FREE, 1);
  store.commit(store.reserve({ ...FREE, quotaType: "deepAnalysis", actionId: "cap" }));

  const first = store.reserve({ ...FREE, quotaType: "deepAnalysis", actionId: "trial-1" });
  assert.equal(first.cost, 40);
  assert.equal(first.trialPart, 40);
  assert.equal(store.commitChecked(first).grant, null);
  const second = store.reserve({ ...FREE, quotaType: "deepAnalysis", actionId: "trial-2" });
  assert.equal(second.cost, 20);
  assert.equal(second.waived, 20);
  store.commit(second);
  assert.equal(balance(store).trial.remaining, 0);

  const blocked = store.reserve({ ...FREE, quotaType: "chat", actionId: "blocked" });
  assert.equal(blocked.allowed, false);
  assert.equal(blocked.reason, "quota_exceeded");
  assert.equal(blocked.totalAvailable, 0);
  assert.equal(blocked.pending, 0);

  clock.now = Date.parse("2027-01-01T00:00:00+08:00");
  assert.equal(balance(store).remaining, 100);
  assert.equal(balance(store).totalAvailable, 100, "体验积分已用完，只剩新月额度");
  spendMonthlyTo(store, FREE, 1);
  const again = store.commitChecked(store.reserve({ ...FREE, quotaType: "chat", actionId: "jan-last" }));
  assert.equal(again.committed, true);
  assert.equal(again.grant.issued, false, "一生一次：第二个月用完不再赠");
  assert.equal(balance(store).trial.used, GRANT.amount);
});

test("v2 换月不吞掉未到期的体验积分；体验积分到期后第二个月用完也不重复发", () => {
  const { store, clock } = createStore();
  spendMonthlyTo(store, FREE, 1);
  store.commit(store.reserve({ ...FREE, quotaType: "deepAnalysis", actionId: "cap" }));

  clock.now = Date.parse("2027-01-01T00:00:00+08:00");
  assert.equal(balance(store).trial.available, GRANT.amount, "换月不吞掉未到期的体验积分");
  assert.equal(balance(store).remaining, 100);
  // 1 月里体验积分（1 月 21 日到期）比月额度（2 月 1 日重置）先到期：先花体验积分
  const january = store.reserve({ ...FREE, quotaType: "receiptBooking", actionId: "jan-book" });
  assert.equal(january.trialPart, 2);
  store.commit(january);
  assert.equal(balance(store).trial.available, GRANT.amount - 2);
  assert.equal(balance(store).remaining, 100);

  // 体验积分过期后，第二个月把月额度用完：不再发第二份
  clock.now = Date.parse("2027-01-22T00:00:00+08:00");
  assert.equal(balance(store).trial.limit, 0);
  spendMonthlyTo(store, FREE, 1);
  const outcome = store.commitChecked(store.reserve({ ...FREE, quotaType: "chat", actionId: "jan-last" }));
  assert.equal(outcome.committed, true);
  assert.equal(outcome.grant.issued, false, "一生一次：第二个月用完不再赠");
  assert.equal(balance(store).trial.limit, 0);
});

test("v2 先到期的先花：体验积分早于月额度到期时先用体验积分，不够再分摊到月额度", () => {
  // 1 月 5 日：体验积分 1 月 27 日到期，早于 2 月 1 日的月额度重置
  const early = createStore({ start: "2027-01-05T10:00:00+08:00" });
  early.db.prepare(
    `INSERT INTO quota_grants (grant_key, kind, amount, issued_at_ms, expires_at_ms, source_action_id)
     VALUES (?, ?, 1, ?, ?, 'seed')`,
  ).run(FREE.subjectId, GRANT.kind, early.clock.now - 9 * DAY, early.clock.now + 22 * DAY);
  const split = early.store.reserve({ ...FREE, quotaType: "receiptBooking", actionId: "split" });
  assert.equal(split.cost, 2);
  assert.equal(split.trialPart, 1);
  assert.equal(split.cost - split.trialPart, 1);
  early.store.commit(split);
  assert.equal(balance(early.store).trial.remaining, 0);
  assert.equal(balance(early.store).remaining, 99);

  // 12 月 22 日获赠、1 月 21 日到期：月额度 1 月 1 日先到期，先花月额度
  const late = createStore({ start: "2026-12-22T10:00:00+08:00" });
  late.db.prepare(
    `INSERT INTO quota_grants (grant_key, kind, amount, issued_at_ms, expires_at_ms, source_action_id)
     VALUES (?, ?, ?, ?, ?, 'seed')`,
  ).run(FREE.subjectId, GRANT.kind, GRANT.amount, late.clock.now, late.clock.now + 30 * DAY);
  const monthlyFirst = late.store.reserve({ ...FREE, quotaType: "receiptBooking", actionId: "monthly-first" });
  assert.equal(monthlyFirst.trialPart, 0);
  assert.equal(balance(late.store).trial.available, GRANT.amount);
});

test("v2 体验积分到期后不可用，月额度不受影响", () => {
  const { store, clock } = createStore();
  spendMonthlyTo(store, FREE, 1);
  store.commit(store.reserve({ ...FREE, quotaType: "deepAnalysis", actionId: "cap" }));
  clock.now += 31 * DAY;
  const after = balance(store);
  assert.equal(after.trial.limit, 0, "过期赠分不再计入");
  assert.equal(after.trial.expiresAt, null);
  assert.equal(after.remaining, 100);
});

test("v2 关联设备共享一份赠分，各自月额度独立", () => {
  const { store } = createStore();
  const linked = { ...FREE, subjectId: "purchase:v2-linked" };
  spendMonthlyTo(store, FREE, 1);
  store.commit(store.reserve({ ...FREE, quotaType: "deepAnalysis", actionId: "cap" }));
  assert.equal(balance(store).trial.limit, GRANT.amount);

  // 未传赠分主体时各按自己的额度主体算：关联设备看不到这份赠分
  assert.equal(balance(store, linked).trial.limit, 0);

  // 用同一赠分主体访问：共享余额，且关联设备自己用完月额度时不再发第二份
  const shared = (identity) => ({ ...identity, grantKey: FREE.subjectId });
  assert.equal(store.peek({ ...shared(linked), quotaType: "credits" }).trial.limit, GRANT.amount);
  spendMonthlyTo(store, shared(linked), 1);
  const outcome = store.commitChecked(store.reserve({ ...shared(linked), quotaType: "chat", actionId: "linked-cap" }));
  assert.equal(outcome.committed, true);
  assert.equal(outcome.grant.issued, false, "同一赠分主体只发一份");
  assert.equal(store.peek({ ...shared(linked), quotaType: "credits" }).trial.limit, GRANT.amount);
});

test("v2 同一余额并发：只剩 1 分时两项操作只有一项获得占用", () => {
  const { store } = createStore();
  spendMonthlyTo(store, FREE, 1);
  const winner = store.reserve({ ...FREE, quotaType: "deepAnalysis", actionId: "race-a" });
  const loser = store.reserve({ ...FREE, quotaType: "deepAnalysis", actionId: "race-b" });
  assert.equal(winner.allowed, true);
  assert.equal(loser.allowed, false);
  store.release(winner);
  assert.equal(balance(store).remaining, 1, "失败可恢复");
});

test("跨月结算回原周期：旧月预留新月提交，不算进新月；缺原周期直接报错", () => {
  const { store, clock, db } = createStore({ start: "2026-12-31T23:59:59+08:00" });
  const reservation = store.reserve({ ...FREE, quotaType: "chat", actionId: "cross" });
  assert.equal(reservation.periodKey, "month:2026-12");
  clock.now += 2000;

  assert.throws(
    () => store.commit({ ...FREE, quotaType: "chat", actionId: reservation.actionId, cost: reservation.cost }),
    /periodKey/,
  );
  assert.equal(store.commitChecked(reservation).committed, true);
  assert.equal(committedSum(db, FREE.subjectId, "month:2026-12"), 2);
  assert.equal(committedSum(db, FREE.subjectId, "month:2027-01"), 0);

  const replay = store.commitChecked(reservation);
  assert.equal(replay.committed, false);
  assert.equal(replay.status, "already_committed");
  store.release(reservation);
  assert.equal(committedSum(db, FREE.subjectId, "month:2026-12"), 2, "已结算的重放不释放");
});

test("预留续期与过期：运行中续期的预留不会被清理，过期预留如实报告未结算", () => {
  const touched = createStore();
  const kept = touched.store.reserve({ ...FREE, quotaType: "chat", actionId: "kept" });
  touched.clock.now += 14 * MINUTE;
  assert.equal(touched.store.touch(kept), true);
  touched.clock.now += 10 * MINUTE;
  touched.store.reserve({ ...FREE, quotaType: "chat", actionId: "other" });
  assert.equal(touched.store.commitChecked(kept).committed, true);

  const stale = createStore();
  const abandoned = stale.store.reserve({ ...FREE, quotaType: "chat", actionId: "abandoned" });
  stale.clock.now += 16 * MINUTE;
  stale.store.reserve({ ...FREE, quotaType: "chat", actionId: "trigger-purge" });
  const outcome = stale.store.commitChecked(abandoned);
  assert.equal(outcome.committed, false);
  assert.equal(outcome.status, "absent");
  assert.equal(stale.store.touch(abandoned), false);
});

test("按实际用量结算：语音预留 3 分钟只用了 1 分钟，差额退回原池", () => {
  const { store } = createStore();
  const reservation = store.reserve({ ...FREE, quotaType: "asr", actionId: "voice", durationSeconds: 180 });
  assert.equal(reservation.cost, 9);
  const outcome = store.commitChecked(reservation, { actualCost: 3 });
  assert.equal(outcome.charged, 3);
  assert.equal(balance(store).remaining, 97);
});

test("路由：v2 开关默认关闭时沿用 60，验收模式开启后下发 100 与体验积分字段", async () => {
  const { app } = createCreditsApp();
  const headers = {
    authorization: "Bearer internal-test-token",
    "x-holo-device-id": DEVICE_ID,
    "x-holo-quota-mode": "credits",
  };
  const off = (await (await app.request("/v1/subscription/status", { headers })).json()).quotas;
  assert.equal(off.credits.limit, 60);
  assert.equal(off.credits.rulesVersion, 1);

  const acceptance = await app.request("/v1/subscription/acceptance", {
    method: "POST",
    headers: { ...headers, "content-type": "application/json" },
    body: JSON.stringify({ mode: "free" }),
  });
  assert.equal(acceptance.status, 200);
  const on = (await acceptance.json()).quotas;
  assert.equal(on.credits.limit, 100);
  assert.equal(on.credits.rulesVersion, 2);
  assert.equal(on.credits.totalAvailable, 100);
  assert.equal(on.receiptBooking.limit, 50);
});

test("路由：跨月完成的请求在原周期结算（聊天与截图入口）", async () => {
  for (const [name, post] of [
    ["chat", (app) => postChat(app, "cross-month")],
    ["vision", (app) => postVisionCapture(app, "cross-month")],
  ]) {
    const clock = { now: Date.parse("2026-12-31T23:59:59+08:00") };
    const { app, db } = createCreditsApp({
      quotaNow: () => new Date(clock.now),
      onModelCall: () => {
        clock.now += 2000;
      },
    });
    await setTier(app, "free");
    assert.equal((await post(app)).status, 200, name);
    assert.equal(committedSum(db, `acceptance:${DEVICE_ID}:free`, "month:2026-12") > 0, true, `${name} 旧周期已结算`);
    assert.equal(committedSum(db, `acceptance:${DEVICE_ID}:free`, "month:2027-01"), 0, `${name} 新月未被扣`);
  }
});

const DEVICE_ID = "credits-v2-device";
const JPEG_BASE64 = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10]).toString("base64");

function createCreditsApp({ quotaNow = null, onModelCall = null } = {}) {
  const database = createDatabase({ dbPath: ":memory:" });
  const provider = {
    async complete({ purpose }) {
      onModelCall?.();
      if (purpose === "vision_capture" || purpose === "vision_extraction") {
        return {
          choices: [{
            message: {
              content: JSON.stringify({
                schemaVersion: 5,
                captureIntent: "bill",
                imageType: "receipt",
                confidence: "high",
                rejectReason: null,
                billing: {
                  paymentStatus: "succeeded",
                  currency: "CNY",
                  merchant: "测试商户",
                  paidAt: "2026-12-07T12:00:00+08:00",
                  paymentChannel: "微信支付",
                  transactions: [{ amount: 38, isIncome: false, note: "测试消费" }],
                },
                tasks: [],
                thought: null,
              }),
            },
            finish_reason: "stop",
          }],
        };
      }
      return { choices: [{ message: { content: "ok" }, finish_reason: "stop" }] };
    },
  };
  return {
    db: database.db,
    app: createApp({
      database,
      quotaNow,
      creditsV2: { rollout: "acceptance", subjects: [] },
      auth: { enforceAppAttest: false },
      holoSessionService: { async verify() { return { internalDiagnostics: true }; } },
      routes: {
        chat: { provider: "test-ai", model: "test-model", temperature: 0, maxTokens: 128 },
        agent_loop: { provider: "test-ai", model: "test-model", temperature: 0, maxTokens: 128 },
        vision_capture: { provider: "test-ai", model: "test-vision", temperature: 0, maxTokens: 512 },
        vision_extraction: { provider: "test-ai", model: "test-vision", temperature: 0, maxTokens: 512 },
      },
      providerOverrides: [["test-ai", provider]],
    }),
  };
}

async function setTier(app, mode) {
  const res = await app.request("/v1/subscription/acceptance", {
    method: "POST",
    headers: {
      authorization: "Bearer internal-test-token",
      "content-type": "application/json",
      "x-holo-device-id": DEVICE_ID,
      "x-holo-quota-mode": "credits",
    },
    body: JSON.stringify({ mode }),
  });
  assert.equal(res.status, 200);
}

async function postChat(app, usageActionId) {
  return app.request("/v1/ai/chat/completions", {
    method: "POST",
    headers: { "content-type": "application/json", "x-holo-device-id": DEVICE_ID, "x-holo-quota-mode": "credits" },
    body: JSON.stringify({ purpose: "chat", stream: false, usageActionId, messages: [{ role: "user", content: "测试" }] }),
  });
}

async function postVisionCapture(app, usageActionId) {
  return app.request("/v1/ai/vision/capture", {
    method: "POST",
    headers: { "content-type": "application/json", "x-holo-device-id": DEVICE_ID, "x-holo-quota-mode": "credits" },
    body: JSON.stringify({ image: JPEG_BASE64, enabledDomains: ["bill", "task", "thought"], usageActionId }),
  });
}
