import assert from "node:assert/strict";
import { test } from "node:test";

import { createApp } from "../src/app.js";
import { createDatabase } from "../src/db/database.js";
import { runMigrations } from "../src/db/migrations.js";
import { createEntitlementStore } from "../src/subscription/entitlementStore.js";
import { createAppleReceiptVerifier } from "../src/subscription/appleReceiptVerifier.js";

// 2026-12-22 P1-01 订阅乱序保护：旧交易延迟到达不得覆盖较新的有效权益。
// 全部使用内存库、合成交易与假苹果客户端，不触达 Apple 或生产数据。

const PLUS_MONTHLY = "com.tangyuxuan.holo.plus.monthly";
const PLUS_YEARLY = "com.tangyuxuan.holo.plus.yearly";
const JSON_HEADERS = { "content-type": "application/json" };

/// 合成已核验交易。purchaseDate 是苹果签名过的购买时间，即购买链内的顺序依据。
function txn(originalTransactionId, transactionId, { purchase, expires, revoked = null, product = PLUS_MONTHLY, environment = "Production" } = {}) {
  return {
    tier: "plus",
    productId: product,
    originalTransactionId,
    latestTransactionId: transactionId,
    environment,
    expiresAt: expires,
    revokedAt: revoked,
    purchaseDate: purchase ?? null,
  };
}

const DEC_1 = "2026-12-01T00:00:00.000Z";
const DEC_15 = "2026-12-15T00:00:00.000Z";
const JAN_15 = "2027-01-15T00:00:00.000Z";
const FEB_15 = "2027-02-15T00:00:00.000Z";

function makeStore(clockMs = Date.parse("2026-12-22T10:00:00.000Z")) {
  const { db } = createDatabase({ dbPath: ":memory:" });
  let clock = clockMs;
  const store = createEntitlementStore(db, { now: () => new Date(clock) });
  return {
    db,
    store,
    advanceTo(ms) { clock = ms; },
  };
}

/// 真实路由 + 按次指定核验结果（假供应商），可选注入时钟
function makeApp({ clockMs, config = {} } = {}) {
  const database = createDatabase({ dbPath: ":memory:" });
  let clock = clockMs ?? Date.now();
  const queue = [];
  const app = createApp({
    database,
    auth: { enforceAppAttest: false },
    appleReceiptVerifier: {
      async verify() {
        const next = queue.shift();
        if (typeof next === "function") return next();
        return next;
      },
    },
    now: () => new Date(clock),
    ...config,
  });
  return {
    app,
    database,
    queue,
    advanceTo(ms) { clock = ms; },
    store: () => createEntitlementStore(database.db, { now: () => new Date(clock) }),
  };
}

function sync(app, deviceId, verified) {
  return app.request("/v1/subscription/sync", {
    method: "POST",
    headers: { ...JSON_HEADERS, "x-holo-device-id": deviceId },
    body: JSON.stringify({ productId: PLUS_MONTHLY, signedTransactionInfo: "jws" }),
  });
}

async function statusOf(app, deviceId) {
  const response = await app.request("/v1/subscription/status", { headers: { "x-holo-device-id": deviceId } });
  assert.equal(response.status, 200);
  return response.json();
}

// —— 存储层 ——

test("新订阅先到、旧订阅后到：权益保持有效，旧交易不覆盖", () => {
  const { store } = makeStore();
  store.applyVerified("d", txn("chain", "t-new", { purchase: DEC_15, expires: JAN_15 }));
  assert.equal(store.get("d").isPlusActive, true);
  const outcome = store.applyVerified("d", txn("chain", "t-old", { purchase: DEC_1, expires: DEC_15 }));
  assert.equal(outcome.decision, "stale_ignored");
  assert.equal(outcome.detail, "older_purchase");
  assert.equal(store.get("d").isPlusActive, true);
  assert.equal(store.get("d").expiresAt, JAN_15);
  assert.equal(store.guardStats().staleIgnored, 1);
});

test("判定依据是购买时间而不是到期日：购买更新但到期更短的交易（年转月）照样采信", () => {
  const { store } = makeStore();
  store.applyVerified("d", txn("chain", "t-yearly", { purchase: DEC_1, expires: FEB_15, product: PLUS_YEARLY }));
  const outcome = store.applyVerified("d", txn("chain", "t-monthly", { purchase: DEC_15, expires: JAN_15 }));
  assert.equal(outcome.decision, "applied");
  assert.equal(store.get("d").expiresAt, JAN_15);
  // 反向：旧交易虽然到期日更晚，也不覆盖
  store.applyVerified("d", txn("chain", "t-yearly", { purchase: DEC_1, expires: FEB_15, product: PLUS_YEARLY }));
  assert.equal(store.get("d").expiresAt, JAN_15);
});

test("没有顺序信息且会降级时暂缓，不凭抵达顺序覆盖", () => {
  const { store } = makeStore();
  store.applyVerified("d", txn("chain", "t-a", { expires: JAN_15 }));
  const outcome = store.applyVerified("d", txn("chain", "t-b", { expires: DEC_15 }));
  assert.equal(outcome.decision, "conflict_deferred");
  assert.equal(store.get("d").isPlusActive, true);
  assert.equal(store.guardStats().conflictDeferred, 1);
});

test("正常续费：购买时间更新的交易覆盖前一条", () => {
  const { store, db } = makeStore();
  store.applyVerified("d", txn("chain", "t-1", { purchase: DEC_1, expires: JAN_1() }));
  const outcome = store.applyVerified("d", txn("chain", "t-2", { purchase: JAN_1(), expires: FEB_15 }));
  assert.deepEqual([outcome.decision, outcome.detail], ["applied", "newer_purchase"]);
  assert.equal(store.get("d").latestTransactionId, "t-2");
  assert.equal(db.prepare("SELECT COUNT(*) AS c FROM subscription_chain_states").get().c, 1);
});

function JAN_1() { return "2027-01-01T00:00:00.000Z"; }

test("重复同步幂等：同一交易重复到达记为 duplicate，权益与链记录不变", () => {
  const { store, db } = makeStore();
  const first = store.applyVerified("d", txn("chain", "t-1", { purchase: DEC_1, expires: JAN_15 }));
  const updatedAt = db.prepare("SELECT updated_at FROM subscription_chain_states").get().updated_at;
  const second = store.applyVerified("d", txn("chain", "t-1", { purchase: DEC_1, expires: JAN_15 }));
  assert.equal(first.decision, "applied");
  assert.equal(second.decision, "duplicate");
  assert.equal(second.applied, true);
  assert.equal(store.guardStats().duplicate, 1);
  assert.equal(db.prepare("SELECT COUNT(*) AS c FROM subscription_chain_states").get().c, 1);
  assert.equal(db.prepare("SELECT COUNT(*) AS c FROM subscription_entitlements").get().c, 1);
});

test("退款：购买更新的交易带撤销时间 → 权益失效", () => {
  const { store } = makeStore();
  store.applyVerified("d", txn("chain", "t-1", { purchase: DEC_1, expires: JAN_15 }));
  store.applyVerified("d", txn("chain", "t-2", { purchase: JAN_1(), expires: FEB_15, revoked: "2027-01-05T00:00:00.000Z" }));
  assert.equal(store.get("d").isPlusActive, false);
  assert.equal(store.get("d").revokedAt, "2027-01-05T00:00:00.000Z");
  // 已撤销后，更旧的有效交易晚到也不能把权益救回来
  store.applyVerified("d", txn("chain", "t-1", { purchase: DEC_1, expires: JAN_15 }));
  assert.equal(store.get("d").isPlusActive, false);
});

test("撤销晚到：同一交易先未撤销、后带撤销 → 失效；撤销不会被撤回", () => {
  const { store } = makeStore();
  store.applyVerified("d", txn("chain", "t-1", { purchase: DEC_1, expires: JAN_15 }));
  const outcome = store.applyVerified("d", txn("chain", "t-1", { purchase: DEC_1, expires: JAN_15, revoked: DEC_15 }));
  assert.deepEqual([outcome.decision, outcome.detail], ["applied", "revocation"]);
  assert.equal(store.get("d").isPlusActive, false);
  const unRevoke = store.applyVerified("d", txn("chain", "t-1", { purchase: DEC_1, expires: JAN_15 }));
  assert.equal(unRevoke.decision, "stale_ignored");
  assert.equal(store.get("d").isPlusActive, false);
});

test("恢复购买：到期后重新同步到续费交易即恢复", () => {
  const { store, advanceTo } = makeStore();
  store.applyVerified("d", txn("chain", "t-1", { purchase: DEC_1, expires: JAN_15 }));
  advanceTo(Date.parse(JAN_15) + 1);
  assert.equal(store.get("d").isPlusActive, false);
  store.applyVerified("d", txn("chain", "t-2", { purchase: JAN_1(), expires: FEB_15 }));
  assert.equal(store.get("d").isPlusActive, true);
  assert.equal(store.get("d").latestTransactionId, "t-2");
});

test("切换账号 / 不同购买链：各链分别保存，设备取有效且购买最新的那条", () => {
  const { store } = makeStore();
  store.applyVerified("d", txn("chain-a", "a-1", { purchase: DEC_1, expires: JAN_15 }));
  store.applyVerified("d", txn("chain-b", "b-1", { purchase: DEC_15, expires: JAN_15 }));
  assert.equal(store.get("d").originalTransactionId, "chain-b");
  // 账号 A 的旧交易再送达：不改变设备当前权益
  store.applyVerified("d", txn("chain-a", "a-1", { purchase: DEC_1, expires: JAN_15 }));
  assert.equal(store.get("d").originalTransactionId, "chain-b");
  // 切回账号 A 并续费：A 成为最新
  store.applyVerified("d", txn("chain-a", "a-2", { purchase: JAN_1(), expires: FEB_15 }));
  assert.equal(store.get("d").originalTransactionId, "chain-a");
  assert.equal(store.ownsPurchase("d", "chain-b"), true);
  assert.equal(store.ownsPurchase("d", "chain-c"), false);
});

test("被撤销的链到期日再长也不生效，另一条有效链照常生效", () => {
  const { store } = makeStore();
  store.applyVerified("d", txn("chain-a", "a-1", { purchase: DEC_15, expires: "2028-01-15T00:00:00.000Z", revoked: DEC_15 }));
  store.applyVerified("d", txn("chain-b", "b-1", { purchase: DEC_1, expires: JAN_15 }));
  assert.equal(store.get("d").originalTransactionId, "chain-b");
  assert.equal(store.get("d").isPlusActive, true);
});

test("沙盒与生产是两条独立的链：沙盒过期同步不影响生产权益", () => {
  const { store } = makeStore();
  store.applyVerified("d", txn("chain", "p-1", { purchase: DEC_1, expires: JAN_15 }));
  store.applyVerified("d", txn("chain", "s-1", { purchase: DEC_15, expires: DEC_15, environment: "Sandbox" }));
  assert.equal(store.get("d").isPlusActive, true);
  assert.equal(store.get("d").environment, "Production");
});

test("并发写入：新旧交易交错到达，最终状态只取决于购买时间", () => {
  const { store } = makeStore();
  const incoming = [
    txn("chain", "t-1", { purchase: DEC_1, expires: JAN_15 }),
    txn("chain", "t-3", { purchase: JAN_1(), expires: "2027-03-15T00:00:00.000Z" }),
    txn("chain", "t-2", { purchase: DEC_15, expires: FEB_15 }),
    txn("chain", "t-1", { purchase: DEC_1, expires: JAN_15 }),
  ];
  for (const order of [[0, 1, 2, 3], [3, 2, 1, 0], [2, 0, 3, 1], [1, 3, 0, 2]]) {
    const { db } = createDatabase({ dbPath: ":memory:" });
    const fresh = createEntitlementStore(db);
    for (const index of order) fresh.applyVerified("d", incoming[index]);
    assert.equal(fresh.get("d").latestTransactionId, "t-3", `order ${order.join("")}`);
    assert.equal(db.prepare("SELECT COUNT(*) AS c FROM subscription_chain_states").get().c, 1);
    assert.equal(db.prepare("SELECT COUNT(*) AS c FROM subscription_entitlements").get().c, 1);
  }
  assert.equal(store.get("d").isPlusActive, false);
});

test("存量数据迁移：旧行回填为无顺序信息的链记录，下一次带购买时间的同步以苹果结果重建", () => {
  const { db } = createDatabase({ dbPath: ":memory:" });
  // 还原到迁移 #39 时的形态：没有链表、权益行没有 purchase_date
  db.exec(`
    DROP TABLE subscription_chain_states;
    ALTER TABLE subscription_entitlements DROP COLUMN purchase_date;
    DELETE FROM schema_version WHERE migration_id = 40;
    INSERT INTO subscription_entitlements (
      device_id, tier, product_id, original_transaction_id, latest_transaction_id,
      environment, expires_at, revoked_at, updated_at
    ) VALUES ('legacy', 'plus', ?, 'chain', 't-legacy', 'Production', ?, NULL, '2026-10-01 00:00:00');
  `);
  db.prepare(`UPDATE subscription_entitlements SET product_id = ?, expires_at = ? WHERE device_id = 'legacy'`)
    .run(PLUS_MONTHLY, JAN_15);
  assert.equal(db.prepare("SELECT tier FROM subscription_entitlements WHERE device_id = 'legacy'").get().tier, "plus");

  runMigrations(db);

  const chain = db.prepare("SELECT * FROM subscription_chain_states WHERE device_id = 'legacy'").get();
  assert.equal(chain.original_transaction_id, "chain");
  assert.equal(chain.purchase_date, null);
  assert.equal(chain.expires_at, JAN_15);

  const store = createEntitlementStore(db, { now: () => new Date("2026-12-22T10:00:00.000Z") });
  assert.equal(store.get("legacy").isPlusActive, true, "迁移不改变现有权益");
  const outcome = store.applyVerified("legacy", txn("chain", "t-legacy", { purchase: DEC_1, expires: JAN_15 }));
  assert.deepEqual([outcome.decision, outcome.detail], ["applied", "legacy_reverified"]);
  assert.equal(store.get("legacy").isPlusActive, true);
  // 存量行补上顺序信息后，旧交易晚到同样被拦下
  const stale = store.applyVerified("legacy", txn("chain", "t-older", { purchase: "2026-11-01T00:00:00.000Z", expires: DEC_15 }));
  assert.equal(stale.decision, "stale_ignored");
  assert.equal(store.get("legacy").isPlusActive, true);
  assert.equal(db.prepare("SELECT COUNT(*) AS c FROM subscription_chain_states WHERE device_id = 'legacy'").get().c, 1);
});

test("回滚开关 shadow：只记录不拦截，仍按旧行为覆盖", () => {
  const { store } = makeStore();
  store.applyVerified("d", txn("chain", "t-new", { purchase: DEC_15, expires: JAN_15 }));
  const outcome = store.applyVerified("d", txn("chain", "t-old", { purchase: DEC_1, expires: DEC_15 }), { force: true });
  assert.equal(outcome.decision, "applied");
  assert.match(outcome.detail, /^shadow_overwrite_/);
  assert.equal(store.get("d").isPlusActive, false);
});

// —— 真实路由（假供应商）——

test("路由：新订阅先到旧订阅后到，响应里能看到本次同步未被采纳", async () => {
  const harness = makeApp();
  harness.queue.push(txn("chain", "t-new", { purchase: DEC_15, expires: JAN_15 }));
  const first = await sync(harness.app, "device-a");
  assert.equal(first.status, 200);
  assert.equal((await first.json()).isPlusActive, true);

  harness.queue.push(txn("chain", "t-old", { purchase: DEC_1, expires: DEC_15 }));
  const second = await (await sync(harness.app, "device-a")).json();
  assert.equal(second.isPlusActive, true);
  assert.deepEqual(second.syncResult, { applied: false, reason: "older_purchase", decision: "stale_ignored" });

  harness.queue.push(txn("chain", "t-new", { purchase: DEC_15, expires: JAN_15 }));
  const third = await (await sync(harness.app, "device-a")).json();
  assert.deepEqual(third.syncResult, { applied: true, reason: null, decision: "duplicate" });
});

test("路由：没有顺序信息的降级同步返回 applied=false，状态接口仍为 plus", async () => {
  const harness = makeApp();
  harness.queue.push(txn("chain", "t-a", { expires: JAN_15 }));
  await sync(harness.app, "device-a");
  harness.queue.push(txn("chain", "t-b", { expires: DEC_15 }));
  const response = await (await sync(harness.app, "device-a")).json();
  assert.equal(response.syncResult.decision, "conflict_deferred");
  assert.equal(response.syncResult.applied, false);
  assert.equal((await statusOf(harness.app, "device-a")).isPlusActive, true);
});

test("路由：退款晚到让权益失效，额度主体回到免费", async () => {
  const harness = makeApp();
  harness.queue.push(txn("chain", "t-1", { purchase: DEC_1, expires: JAN_15 }));
  const plus = await (await sync(harness.app, "device-a")).json();
  harness.queue.push(txn("chain", "t-2", { purchase: JAN_1(), expires: FEB_15, revoked: "2027-01-05T00:00:00.000Z" }));
  const refunded = await (await sync(harness.app, "device-a")).json();
  assert.equal(plus.isPlusActive, true);
  assert.equal(refunded.isPlusActive, false);
  assert.equal(refunded.tier, "free");
  assert.equal((await statusOf(harness.app, "device-a")).tier, "free");
});

test("路由：设备数上限不拦本设备已持有购买链的续期，即使当前生效的是另一条链", async () => {
  const harness = makeApp({ config: { subscription: { deviceLimit: 3 } } });
  harness.queue.push(txn("chain-a", "a-1", { purchase: DEC_1, expires: JAN_15 }));
  assert.equal((await sync(harness.app, "device-a")).status, 200);
  harness.queue.push(txn("chain-b", "b-1", { purchase: DEC_15, expires: JAN_15 }));
  assert.equal((await sync(harness.app, "device-a")).status, 200);
  for (const deviceId of ["device-b", "device-c"]) {
    harness.queue.push(txn("chain-a", "a-1", { purchase: DEC_1, expires: JAN_15 }));
    assert.equal((await sync(harness.app, deviceId)).status, 200);
  }

  // 此时 chain-a 已绑 3 台设备，达到上限：新设备被拒
  harness.queue.push(txn("chain-a", "a-1", { purchase: DEC_1, expires: JAN_15 }));
  const rejected = await sync(harness.app, "device-d");
  assert.equal(rejected.status, 409);
  assert.equal((await rejected.json()).error.code, "SUBSCRIPTION_DEVICE_LIMIT");

  // device-a 自己续期 chain-a（当前生效的是 chain-b）不受上限影响
  harness.queue.push(txn("chain-a", "a-2", { purchase: JAN_1(), expires: FEB_15 }));
  const renewal = await sync(harness.app, "device-a");
  assert.equal(renewal.status, 200);
  assert.equal((await renewal.json()).syncResult.decision, "applied");
});

test("路由：shadow 策略下旧交易仍会覆盖（回滚开关，行为同改动前）", async () => {
  const harness = makeApp({ config: { subscription: { outOfOrderPolicy: "shadow" } } });
  harness.queue.push(txn("chain", "t-new", { purchase: DEC_15, expires: JAN_15 }));
  await sync(harness.app, "device-a");
  harness.queue.push(txn("chain", "t-old", { purchase: DEC_1, expires: DEC_15 }));
  const response = await (await sync(harness.app, "device-a")).json();
  assert.equal(response.isPlusActive, false);
  assert.equal(response.syncResult.applied, true);
  assert.match(response.syncResult.reason, /^shadow_overwrite_/);
});

// —— 核验器：购买链最新交易与苹果接口超时 ——

function jwsOf(payload) {
  return `h.${Buffer.from(JSON.stringify(payload)).toString("base64url")}.s`;
}

function decoded(overrides = {}) {
  return {
    transactionId: "t-old",
    originalTransactionId: "chain",
    bundleId: "com.tangyuxuan.holo-app",
    productId: PLUS_MONTHLY,
    environment: "Production",
    purchaseDate: Date.parse(DEC_1),
    expiresDate: Date.parse(DEC_15),
    revocationDate: null,
    ...overrides,
  };
}

function makeVerifier({ jwsToDecoded, client, appleRequestTimeoutMs }) {
  return createAppleReceiptVerifier(
    { appleVerificationMode: "production", apple: { bundleId: "com.tangyuxuan.holo-app", appAppleId: 1 } },
    {
      makeVerifier: () => ({
        async verifyAndDecodeTransaction(jws) {
          const found = jwsToDecoded[jws];
          if (!found) throw new Error("VERIFICATION_FAILURE");
          return found;
        },
      }),
      makeClient: () => () => client,
      appleRequestTimeoutMs,
    },
  );
}

test("核验器：客户端上传旧交易时，以购买链里购买时间最新的交易为准", async () => {
  const oldTxn = decoded();
  const newTxn = decoded({ transactionId: "t-new", purchaseDate: Date.parse(DEC_15), expiresDate: Date.parse(JAN_15) });
  const deviceJws = jwsOf({ bundleId: "com.tangyuxuan.holo-app" });
  const oldJws = jwsOf({});
  const newJws = jwsOf({});
  const verifier = makeVerifier({
    jwsToDecoded: { [deviceJws]: oldTxn, [oldJws]: oldTxn, [newJws]: newTxn },
    client: {
      async getTransactionInfo() { return { signedTransactionInfo: oldJws }; },
      async getAllSubscriptionStatuses() {
        return { data: [{ lastTransactions: [{ status: 2, signedTransactionInfo: newJws }, { status: 2, signedTransactionInfo: oldJws }] }] };
      },
    },
  });
  const verified = await verifier.verify({ signedTransactionInfo: deviceJws });
  assert.equal(verified.latestTransactionId, "t-new");
  assert.equal(verified.expiresAt, JAN_15);
  assert.equal(verified.purchaseDate, DEC_15);
});

test("核验器：链状态里最新交易带退款 → 返回撤销时间", async () => {
  const base = decoded();
  const refunded = decoded({ transactionId: "t-new", purchaseDate: Date.parse(DEC_15), expiresDate: Date.parse(JAN_15), revocationDate: Date.parse("2026-12-20T00:00:00.000Z") });
  const deviceJws = jwsOf({ bundleId: "com.tangyuxuan.holo-app" });
  const baseJws = jwsOf({});
  const refundedJws = jwsOf({});
  const verifier = makeVerifier({
    jwsToDecoded: { [deviceJws]: base, [baseJws]: base, [refundedJws]: refunded },
    client: {
      async getTransactionInfo() { return { signedTransactionInfo: baseJws }; },
      async getAllSubscriptionStatuses() {
        return { data: [{ lastTransactions: [{ signedTransactionInfo: refundedJws }] }] };
      },
    },
  });
  const verified = await verifier.verify({ signedTransactionInfo: deviceJws });
  assert.equal(verified.latestTransactionId, "t-new");
  assert.equal(verified.revokedAt, "2026-12-20T00:00:00.000Z");
});

test("核验器：单笔对账超时 → 按离线验签结果放行并带上购买时间", async () => {
  const offline = decoded();
  const deviceJws = jwsOf({ bundleId: "com.tangyuxuan.holo-app" });
  const verifier = makeVerifier({
    jwsToDecoded: { [deviceJws]: offline },
    appleRequestTimeoutMs: 20,
    client: { getTransactionInfo() { return new Promise(() => {}); } },
  });
  const startedAt = Date.now();
  const verified = await verifier.verify({ signedTransactionInfo: deviceJws });
  assert.ok(Date.now() - startedAt < 2000, "超时后必须及时返回");
  assert.equal(verified.latestTransactionId, "t-old");
  assert.equal(verified.purchaseDate, DEC_1);
});

test("核验器：单笔对账成功但链状态查询超时 → 以单笔结果继续", async () => {
  const single = decoded();
  const deviceJws = jwsOf({ bundleId: "com.tangyuxuan.holo-app" });
  const singleJws = jwsOf({});
  const verifier = makeVerifier({
    jwsToDecoded: { [deviceJws]: single, [singleJws]: single },
    appleRequestTimeoutMs: 20,
    client: {
      async getTransactionInfo() { return { signedTransactionInfo: singleJws }; },
      getAllSubscriptionStatuses() { return new Promise(() => {}); },
    },
  });
  const verified = await verifier.verify({ signedTransactionInfo: deviceJws });
  assert.equal(verified.latestTransactionId, "t-old");
});

test("核验器：对账超时的旧交易落到存储层仍被乱序保护拦下", async () => {
  const harness = makeApp();
  harness.queue.push(txn("chain", "t-new", { purchase: DEC_15, expires: JAN_15 }));
  await sync(harness.app, "device-a");
  const offline = decoded();
  const deviceJws = jwsOf({ bundleId: "com.tangyuxuan.holo-app" });
  const verifier = makeVerifier({
    jwsToDecoded: { [deviceJws]: offline },
    appleRequestTimeoutMs: 20,
    client: { getTransactionInfo() { return new Promise(() => {}); } },
  });
  const verified = await verifier.verify({ signedTransactionInfo: deviceJws });
  harness.queue.push(verified);
  const response = await (await sync(harness.app, "device-a")).json();
  assert.equal(response.syncResult.decision, "stale_ignored");
  assert.equal(response.isPlusActive, true);
});
