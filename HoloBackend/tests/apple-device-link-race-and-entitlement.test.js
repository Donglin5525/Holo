// B1 验收矩阵（2026-12-19）：Apple 设备绑定的跨端权益、迟到写竞态、新旧版本兼容。
//
// 两组入口：
// - 现网真实路由（createApp / app.js）：验证「接入前后都必须成立」的公开契约——
//   跨端共享、额度主体、解绑失效、到期/退款/验收覆盖，以及新客户端带新请求头打到旧路由时行为不变。
// - 绑定模块（appleDeviceLinkService，路由体与 AI1 接入后的 app.js 逐字等价）：
//   验证迟到写拒绝、附带绑定与退化兼容——这些能力 app.js 接入后才对外生效。
//
// 维护者：AI3。身份校验原因分类见 apple-identity-failure-classification.test.js。
import assert from "node:assert/strict";
import { test } from "node:test";

import { Hono } from "hono";
import { SignJWT, exportJWK, generateKeyPair } from "jose";

import { createApp } from "../src/app.js";
import { replayAccountSubject } from "../src/usage/completionReplayCache.js";
import { createErrorResponse, GatewayError } from "../src/errors.js";
import { createAppleIdentityVerifier } from "../src/auth/appleIdentityVerifier.js";
import {
  APPLE_DEVICE_LINK_GENERATION_TABLE_DDL,
  createAppleDeviceLinkStore,
} from "../src/auth/appleDeviceLinkStore.js";
import { APPLE_LINK_SOURCE, createAppleDeviceLinkService } from "../src/auth/appleDeviceLinkService.js";
import { createDatabase } from "../src/db/database.js";
import { createAcceptanceStore } from "../src/subscription/acceptanceStore.js";
import { createEntitlementResolver } from "../src/subscription/entitlementResolver.js";
import { createEntitlementStore } from "../src/subscription/entitlementStore.js";

const IOS_CLIENT_ID = "com.tangyuxuan.holo-app";
const MAC_CLIENT_ID = "com.tangyuxuan.holo-app.mac";
const LINK_PATH = "/v1/auth/apple/link-device";
const PLUS_MONTHLY = "com.tangyuxuan.holo.plus.monthly";
const IPHONE = "iphone-device-1";
const MAC = "mac-device-1";
const SHARED_DEVICE = "shared-device-1";
const JSON_HEADERS = { "content-type": "application/json" };

/// 可控时钟的模拟 Apple：签发指定账号 / 受众 / 有效期的 identity token
async function makeApple() {
  const { privateKey, publicKey } = await generateKeyPair("RS256");
  const publicJwk = Object.assign(await exportJWK(publicKey), { kid: "apple-race-key", alg: "RS256" });
  let current = new Date("2026-12-19T00:00:00.000Z");
  const verifier = createAppleIdentityVerifier({
    clientIds: [IOS_CLIENT_ID, MAC_CLIENT_ID],
    jwks: { keys: [publicJwk] },
    now: () => current,
  });
  return {
    verifier,
    advanceTo(date) { current = date; },
    async token(sub, { aud = IOS_CLIENT_ID, ttlSeconds = 300 } = {}) {
      const iat = Math.floor(current.getTime() / 1000);
      return new SignJWT({ sub })
        .setProtectedHeader({ alg: "RS256", kid: "apple-race-key" })
        .setIssuer("https://appleid.apple.com").setAudience(aud)
        .setIssuedAt(iat).setExpirationTime(iat + ttlSeconds)
        .sign(privateKey);
    },
  };
}

function plusPurchase(originalTransactionId, {
  expiresAt = new Date(Date.now() + 30 * 24 * 3600 * 1000).toISOString(),
  revokedAt = null,
  latestTransactionId = `tid-${originalTransactionId}`,
} = {}) {
  return { tier: "plus", productId: PLUS_MONTHLY, originalTransactionId, latestTransactionId,
    environment: "Production", expiresAt, revokedAt };
}

/// 现网真实路由的应用；直购结果可按次切换（receiptVerifier 只收到请求体，不含设备号）
async function makeLiveApp(apple, overrides = {}) {
  const database = createDatabase({ dbPath: ":memory:" });
  const receipt = { current: plusPurchase("otid-a") };
  const app = createApp({
    database,
    auth: { enforceAppAttest: false },
    appleIdentityVerifier: apple.verifier,
    appleReceiptVerifier: { async verify() { return receipt.current; } },
    ...overrides,
  });
  return { app, database, receipt };
}

/// 已配置的撤销服务替身：记录撤销次数，不触达 Apple
function configuredRevoke() {
  const calls = { revoke: 0 };
  return {
    calls,
    appleRevokeService: {
      isConfigured: () => true,
      async revoke() { calls.revoke += 1; return { ok: true }; },
      async exchangeAuthorizationCode() { return { refreshToken: "refresh" }; },
    },
    appleTokenStore: { configured: true, save() {}, lookup() { return "stored-refresh-token"; }, remove() {} },
  };
}

async function statusOf(app, deviceId) {
  const response = await app.request("/v1/subscription/status", { headers: { "x-holo-device-id": deviceId } });
  assert.equal(response.status, 200);
  return response.json();
}

async function syncPurchase(app, deviceId) {
  const response = await app.request("/v1/subscription/sync", {
    method: "POST",
    headers: { ...JSON_HEADERS, "x-holo-device-id": deviceId },
    body: JSON.stringify({ productId: PLUS_MONTHLY, signedTransactionInfo: "jws" }),
  });
  assert.equal(response.status, 200);
}

async function linkDevice(app, deviceId, token, headers = {}) {
  return app.request(LINK_PATH, {
    method: "POST",
    headers: { ...JSON_HEADERS, "x-holo-device-id": deviceId, ...headers },
    body: JSON.stringify({ identityToken: token }),
  });
}

async function unlinkDevice(app, deviceId, headers = {}) {
  return app.request(LINK_PATH, { method: "DELETE", headers: { "x-holo-device-id": deviceId, ...headers } });
}

/// 真实组件直读同一库：权益来源与额度主体（status 响应不下发 usageSubjectId）
function resolverFor(database) {
  return createEntitlementResolver({
    entitlementStore: createEntitlementStore(database.db),
    acceptanceStore: createAcceptanceStore(database.db),
    appleDeviceLinkStore: createAppleDeviceLinkStore(database.db),
  });
}

// ---------------------------------------------------------------------------
// 现网真实路由：接入前后都必须成立的契约
// ---------------------------------------------------------------------------

test("B1-01 同账号 iPhone 直购 + Mac 无直购：两端可用 Plus、同一额度主体、重复绑定不重复送额度", async () => {
  const apple = await makeApple();
  const { app, receipt, database } = await makeLiveApp(apple);
  const resolver = resolverFor(database);

  receipt.current = plusPurchase("otid-a");
  await syncPurchase(app, IPHONE);
  assert.equal((await linkDevice(app, IPHONE, await apple.token("apple-user-a"))).status, 200);

  // Mac 绑定前：free，额度主体是自己
  assert.equal((await statusOf(app, MAC)).tier, "free");
  assert.equal(resolver.resolve(MAC).usageSubjectId, `purchase:${MAC}`);

  // Mac 用同一 Apple ID（Mac 受众）新授权绑定
  const macLink = await linkDevice(app, MAC, await apple.token("apple-user-a", { aud: MAC_CLIENT_ID }));
  assert.equal(macLink.status, 200);
  assert.deepEqual(await macLink.json(), { ok: true, linked: true });

  const macStatus = await statusOf(app, MAC);
  const iPhoneStatus = await statusOf(app, IPHONE);
  assert.equal(macStatus.tier, "plus");
  assert.equal(macStatus.isPlusActive, true);
  assert.equal(resolver.resolve(MAC).usageSubjectId, `purchase:${IPHONE}`, "共享设备使用原权益归属主体的额度");
  assert.deepEqual(macStatus.quotas, iPhoneStatus.quotas, "两端读到的是同一份额度");

  // 重复绑定：额度不变、绑定不重复
  await linkDevice(app, MAC, await apple.token("apple-user-a", { aud: MAC_CLIENT_ID }));
  assert.deepEqual((await statusOf(app, MAC)).quotas, iPhoneStatus.quotas);
  const devices = createAppleDeviceLinkStore(database.db).listDeviceIdsByAppleSub("apple-user-a");
  assert.deepEqual(devices.sort(), [IPHONE, MAC].sort());
});

test("B1-02 无购买的 B 账号在另一设备登录：不继承 A 的 Plus，也不进入 A 的关联设备", async () => {
  const apple = await makeApple();
  const { app, receipt, database } = await makeLiveApp(apple);
  const resolver = resolverFor(database);

  receipt.current = plusPurchase("otid-a");
  await syncPurchase(app, IPHONE);
  await linkDevice(app, IPHONE, await apple.token("apple-user-a"));

  assert.equal((await linkDevice(app, SHARED_DEVICE, await apple.token("apple-user-b"))).status, 200);

  const status = await statusOf(app, SHARED_DEVICE);
  assert.equal(status.tier, "free");
  assert.equal(status.isPlusActive, false);
  assert.equal(resolver.resolve(SHARED_DEVICE).usageSubjectId, `purchase:${SHARED_DEVICE}`);
  const links = createAppleDeviceLinkStore(database.db);
  assert.equal(links.getAppleSub(SHARED_DEVICE), "apple-user-b");
  assert.deepEqual(links.listDeviceIdsByAppleSub("apple-user-a"), [IPHONE], "B 的设备不在 A 的关联设备内");
});

test("B1-03 旧凭证过期被拒不写绑定；本机有效直购不受影响；新授权可恢复共享", async () => {
  const apple = await makeApple();
  const { app, receipt, database } = await makeLiveApp(apple);
  const resolver = resolverFor(database);

  receipt.current = plusPurchase("otid-a");
  await syncPurchase(app, IPHONE);
  await linkDevice(app, IPHONE, await apple.token("apple-user-a"));

  // Mac 上保存的凭证是 5 分钟前签发的
  const staleToken = await apple.token("apple-user-a", { aud: MAC_CLIENT_ID });
  apple.advanceTo(new Date("2026-12-19T00:06:00.000Z"));
  const rejected = await linkDevice(app, MAC, staleToken);
  assert.equal(rejected.status, 401);
  assert.equal((await rejected.json()).error.code, "INVALID_APPLE_IDENTITY");
  assert.equal(createAppleDeviceLinkStore(database.db).getAppleSub(MAC), null);

  // 绑定失败不影响任何一端已有权益：iPhone 直购仍在，Mac 仍 free（没有被误授）
  assert.equal((await statusOf(app, IPHONE)).tier, "plus");
  assert.equal((await statusOf(app, MAC)).tier, "free");

  // 新授权（新凭证）恢复
  assert.equal((await linkDevice(app, MAC, await apple.token("apple-user-a", { aud: MAC_CLIENT_ID }))).status, 200);
  assert.equal((await statusOf(app, MAC)).tier, "plus");
  assert.equal(resolver.resolve(MAC).usageSubjectId, `purchase:${IPHONE}`);
});

test("B1-06 绑定成功后只需重取状态即生效，无需再写绑定", async () => {
  const apple = await makeApple();
  const { app, receipt, database } = await makeLiveApp(apple);
  receipt.current = plusPurchase("otid-a");
  await syncPurchase(app, IPHONE);
  await linkDevice(app, IPHONE, await apple.token("apple-user-a"));

  await linkDevice(app, MAC, await apple.token("apple-user-a", { aud: MAC_CLIENT_ID }));
  // 状态查询可以重复任意次，结果一致，且绑定表只有一行属于 Mac
  assert.equal((await statusOf(app, MAC)).tier, "plus");
  assert.equal((await statusOf(app, MAC)).tier, "plus");
  const row = database.db.prepare("SELECT COUNT(*) AS count FROM apple_device_links WHERE device_id = ?").get(MAC);
  assert.equal(row.count, 1);
});

test("B1-08 主动退出 / Apple 撤销 / 账号删除：共享权益失效且不复活，本机直购不受影响", async () => {
  // 主动退出
  {
    const apple = await makeApple();
    const { app, receipt } = await makeLiveApp(apple);
    receipt.current = plusPurchase("otid-a");
    await syncPurchase(app, IPHONE);
    await linkDevice(app, IPHONE, await apple.token("apple-user-a"));
    await linkDevice(app, MAC, await apple.token("apple-user-a", { aud: MAC_CLIENT_ID }));
    assert.equal((await statusOf(app, MAC)).tier, "plus");

    assert.equal((await unlinkDevice(app, MAC)).status, 200);
    assert.equal((await statusOf(app, MAC)).tier, "free", "退出后共享权益失效");
    assert.equal((await statusOf(app, MAC)).tier, "free", "重复查询不会复活");
    assert.equal((await statusOf(app, IPHONE)).tier, "plus", "本机直购不受影响");
  }

  // Apple 撤销（账号删除链路）：该 Apple 账号名下所有设备的绑定被清除，撤销凭据即焚
  {
    const apple = await makeApple();
    const revoke = configuredRevoke();
    const { app, receipt, database } = await makeLiveApp(apple, revoke);
    receipt.current = plusPurchase("otid-a");
    await syncPurchase(app, IPHONE);
    await linkDevice(app, IPHONE, await apple.token("apple-user-a"));
    await linkDevice(app, MAC, await apple.token("apple-user-a", { aud: MAC_CLIENT_ID }));
    assert.equal((await statusOf(app, MAC)).tier, "plus");

    const token = await apple.token("apple-user-a", { aud: MAC_CLIENT_ID });
    const revoked = await app.request("/v1/auth/apple/revoke", {
      method: "POST", headers: JSON_HEADERS, body: JSON.stringify({ identityToken: token }),
    });
    assert.equal(revoked.status, 200);
    assert.deepEqual(await revoked.json(), { ok: true });
    assert.equal(revoke.calls.revoke, 1);
    assert.equal(createAppleDeviceLinkStore(database.db).getAppleSub(IPHONE), null);
    assert.equal(createAppleDeviceLinkStore(database.db).getAppleSub(MAC), null);
    assert.equal((await statusOf(app, MAC)).tier, "free");
    assert.equal((await statusOf(app, IPHONE)).tier, "plus", "直购按既有语义保留");
  }

  // 撤销服务未配置（既有语义）：503，绑定保持不动——由客户端退出时的解绑负责本机
  {
    const apple = await makeApple();
    const { app, receipt, database } = await makeLiveApp(apple);
    receipt.current = plusPurchase("otid-a");
    await syncPurchase(app, IPHONE);
    await linkDevice(app, MAC, await apple.token("apple-user-a", { aud: MAC_CLIENT_ID }));
    const revoked = await app.request("/v1/auth/apple/revoke", {
      method: "POST", headers: JSON_HEADERS,
      body: JSON.stringify({ identityToken: await apple.token("apple-user-a", { aud: MAC_CLIENT_ID }) }),
    });
    assert.equal(revoked.status, 503);
    assert.equal(createAppleDeviceLinkStore(database.db).getAppleSub(MAC), "apple-user-a");
  }
});

test("B1-09 权益到期 / 退款 / 验收覆盖：按既有规则读取，无误授或额外额度", async () => {
  const apple = await makeApple();
  const { app, receipt, database } = await makeLiveApp(apple);
  const resolver = resolverFor(database);
  await syncPurchase(app, IPHONE);
  await linkDevice(app, IPHONE, await apple.token("apple-user-a"));
  await linkDevice(app, MAC, await apple.token("apple-user-a", { aud: MAC_CLIENT_ID }));

  // 到期：直购设备与共享设备一起回到 free
  receipt.current = plusPurchase("otid-a", { expiresAt: new Date(Date.now() - 1000).toISOString() });
  await syncPurchase(app, IPHONE);
  assert.equal((await statusOf(app, IPHONE)).tier, "free");
  assert.equal((await statusOf(app, MAC)).tier, "free");

  // 续费恢复：共享设备随之恢复，仍用原归属主体
  receipt.current = plusPurchase("otid-a");
  await syncPurchase(app, IPHONE);
  assert.equal((await statusOf(app, MAC)).tier, "plus");
  assert.equal(resolver.resolve(MAC).usageSubjectId, `purchase:${IPHONE}`);

  // 退款：一起失效
  receipt.current = plusPurchase("otid-a", { revokedAt: new Date().toISOString() });
  await syncPurchase(app, IPHONE);
  assert.equal((await statusOf(app, IPHONE)).tier, "free");
  assert.equal((await statusOf(app, MAC)).tier, "free");

  // 验收覆盖只作用于被覆盖的那台设备，优先级高于直购与共享，主体独立。
  // 退款后重新购买是一条新交易（同一购买链、新交易号）：被撤销的那条不会自己恢复
  receipt.current = plusPurchase("otid-a", { latestTransactionId: "tid-otid-a-repurchase" });
  await syncPurchase(app, IPHONE);
  createAcceptanceStore(database.db).set(MAC, "free");
  assert.equal((await statusOf(app, MAC)).tier, "free", "验收覆盖为 free 时不继承共享 Plus");
  assert.equal(resolver.resolve(MAC).usageSubjectId, `acceptance:${MAC}:free`);
  assert.equal((await statusOf(app, IPHONE)).tier, "plus");
  createAcceptanceStore(database.db).clear(MAC);
  assert.equal((await statusOf(app, MAC)).tier, "plus");

  // 两种额度口径都能读取，形状不变
  const legacy = await app.request("/v1/subscription/status", { headers: { "x-holo-device-id": MAC } });
  const credits = await app.request("/v1/subscription/status", {
    headers: { "x-holo-device-id": MAC, "x-holo-quota-mode": "credits" },
  });
  assert.equal((await legacy.json()).isPlusActive, true);
  assert.equal((await credits.json()).isPlusActive, true);
});

test("B1-10 新客户端连旧路由：带新增请求头的请求行为与之前逐字一致", async () => {
  const apple = await makeApple();
  const { app, database } = await makeLiveApp(apple);
  const newClientHeaders = {
    "x-holo-link-generation": "7",
    "x-holo-link-source": APPLE_LINK_SOURCE.NEW_AUTHORIZATION,
    "x-holo-app-version": "1.2.4",
  };
  const response = await linkDevice(app, MAC, await apple.token("apple-user-a", { aud: MAC_CLIENT_ID }), newClientHeaders);
  assert.equal(response.status, 200, "旧路由忽略未知请求头");
  assert.deepEqual(await response.json(), { ok: true, linked: true });
  assert.equal(createAppleDeviceLinkStore(database.db).getAppleSub(MAC), "apple-user-a");

  // 旧客户端连新模块见下方「旧客户端不带新头」用例
});

// ---------------------------------------------------------------------------
// 绑定模块：迟到写拒绝（代次表已建出）与退化兼容
// ---------------------------------------------------------------------------

async function readJsonLikeApp(context) {
  try { return await context.req.json(); } catch { throw new GatewayError("INVALID_JSON", "Request body must be valid JSON", 400); }
}

/// 模块路由（与 AI1 接入后的 app.js 路由体逐字等价）。可控延迟注入在 verifier 与 getDeviceId 上。
async function makeModuleApp(apple, { withGenerationTable }) {
  const database = createDatabase({ dbPath: ":memory:" });
  // 迁移 34 已把代次表落进标准建库流程；「无表」分支要显式删表来模拟迁移未执行的旧库
  if (withGenerationTable) {
    database.db.exec(APPLE_DEVICE_LINK_GENERATION_TABLE_DDL);
  } else {
    database.db.exec("DROP TABLE IF EXISTS apple_device_link_generations");
  }
  const appleDeviceLinkStore = createAppleDeviceLinkStore(database.db);
  const entitlementStore = createEntitlementStore(database.db);
  const gates = { verify: null, device: null };
  const service = createAppleDeviceLinkService({
    appleIdentityVerifier: {
      async verify(token) {
        if (gates.verify) await gates.verify(token);
        return apple.verifier.verify(token);
      },
    },
    appleDeviceLinkStore,
    getDeviceId: async (context) => {
      if (gates.device) await gates.device(context);
      return context.req.header("x-holo-device-id");
    },
  });
  const app = new Hono();
  app.post(LINK_PATH, async (context) => {
    try { return await service.handleLinkRequest(context, await readJsonLikeApp(context)); }
    catch (error) { return createErrorResponse(context, error); }
  });
  app.delete(LINK_PATH, async (context) => {
    try { return await service.handleUnlinkRequest(context); }
    catch (error) { return createErrorResponse(context, error); }
  });
  const resolver = createEntitlementResolver({
    entitlementStore,
    acceptanceStore: createAcceptanceStore(database.db),
    appleDeviceLinkStore,
  });
  return { app, service, database, gates, resolver, entitlementStore, appleDeviceLinkStore };
}

const generation = (value) => ({ "x-holo-link-generation": String(value) });
/// 一次性闸门：await hold() 挂起到 release() 被调用
function latch() {
  let release;
  const promise = new Promise((resolve) => { release = resolve; });
  return { hold: () => promise, release };
}

test("B1-07 A 的绑定晚于「退出 → B 登录」到达：被拒，设备最终属于 B，B 不继承 A 的会员", async () => {
  const apple = await makeApple();
  const { app, gates, resolver, entitlementStore, appleDeviceLinkStore } = await makeModuleApp(apple, { withGenerationTable: true });
  entitlementStore.upsertVerified(IPHONE, plusPurchase("otid-a"));
  const tokenA = await apple.token("apple-user-a");
  const tokenB = await apple.token("apple-user-b");

  // A 登录共用设备：绑定请求挂在身份校验（网络迟到的等价物）
  const holdA = latch();
  gates.verify = async (token) => { if (token === tokenA) await holdA.hold(); };
  const lateA = linkDevice(app, SHARED_DEVICE, tokenA, generation(1));
  await new Promise((resolve) => setImmediate(resolve));

  // 用户退出（代次 2），B 登录（代次 3）并完成绑定
  assert.equal((await unlinkDevice(app, SHARED_DEVICE, generation(2))).status, 200);
  assert.equal((await linkDevice(app, SHARED_DEVICE, tokenB, generation(3))).status, 200);
  assert.equal(resolver.resolve(SHARED_DEVICE).tier, "free");

  // A 的绑定这时才到达服务端
  holdA.release();
  const late = await lateA;
  assert.equal(late.status, 409);
  const body = await late.json();
  assert.equal(body.error.code, "APPLE_LINK_STALE");
  assert.equal(body.error.currentGeneration, 3, "回传当前代次供客户端对齐");

  // 核对最终关联与权益：设备属于 B，B 拿不到 A 的 Plus
  assert.equal(resolver.resolve(SHARED_DEVICE).tier, "free");
  assert.equal(resolver.resolve(SHARED_DEVICE).usageSubjectId, `purchase:${SHARED_DEVICE}`);
  assert.equal(
    appleDeviceLinkStore.getAppleSub(SHARED_DEVICE), "apple-user-b",
    "最终绑定是当前授权账号",
  );
});

test("B1-07 A 的解绑晚于「B 登录」到达：不删 B 的绑定，B 的共享不丢", async () => {
  const apple = await makeApple();
  const { app, gates, resolver, appleDeviceLinkStore } = await makeModuleApp(apple, { withGenerationTable: true });
  await linkDevice(app, SHARED_DEVICE, await apple.token("apple-user-a"), generation(1));

  // A 退出：解绑请求挂在设备校验
  const holdUnlink = latch();
  gates.device = async (context) => { if (context.req.method === "DELETE") await holdUnlink.hold(); };
  const lateUnlink = unlinkDevice(app, SHARED_DEVICE, generation(2));
  await new Promise((resolve) => setImmediate(resolve));

  // B 登录并完成绑定
  assert.equal((await linkDevice(app, SHARED_DEVICE, await apple.token("apple-user-b"), generation(3))).status, 200);

  holdUnlink.release();
  const late = await lateUnlink;
  assert.equal(late.status, 409);
  assert.equal((await late.json()).error.code, "APPLE_LINK_STALE");
  assert.equal(appleDeviceLinkStore.getAppleSub(SHARED_DEVICE), "apple-user-b", "迟到的解绑没有删掉 B 的绑定");
  assert.equal(resolver.resolve(SHARED_DEVICE).usageSubjectId, `purchase:${SHARED_DEVICE}`);
});

test("B1-07 退出后迟到的旧绑定不复活共享权益；同代次幂等、同代次换账号被拒", async () => {
  const apple = await makeApple();
  const { app, gates, resolver, entitlementStore, appleDeviceLinkStore } = await makeModuleApp(apple, { withGenerationTable: true });
  entitlementStore.upsertVerified(IPHONE, plusPurchase("otid-a"));
  const tokenA = await apple.token("apple-user-a");

  const holdA = latch();
  gates.verify = async (token) => { if (token === tokenA) await holdA.hold(); };
  const lateA = linkDevice(app, SHARED_DEVICE, tokenA, generation(1));
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal((await unlinkDevice(app, SHARED_DEVICE, generation(2))).status, 200);
  holdA.release();
  assert.equal((await lateA).status, 409);
  assert.equal(appleDeviceLinkStore.getAppleSub(SHARED_DEVICE), null, "解绑水位挡住了迟到的绑定");
  assert.equal(resolver.resolve(SHARED_DEVICE).tier, "free");

  gates.verify = null;
  // iPhone 有直购并绑到账号 A，Mac 随后用 A 登录
  assert.equal((await linkDevice(app, IPHONE, await apple.token("apple-user-a"), generation(4))).status, 200);
  // 同代次同账号重放：幂等成功
  assert.equal((await linkDevice(app, MAC, await apple.token("apple-user-a"), generation(5))).status, 200);
  assert.equal((await linkDevice(app, MAC, await apple.token("apple-user-a"), generation(5))).status, 200);
  assert.equal(resolver.resolve(MAC).tier, "plus");
  // 同代次却换了账号：不可能是一次合法的新登录，拒绝
  const swapped = await linkDevice(app, MAC, await apple.token("apple-user-b"), generation(5));
  assert.equal(swapped.status, 409);
  assert.equal(appleDeviceLinkStore.getAppleSub(MAC), "apple-user-a");
  assert.equal(resolver.resolve(MAC).tier, "plus", "仍是原账号的共享权益");
});

test("旧客户端连新模块（不带新请求头）：无条件写入，且不动代次水位", async () => {
  const apple = await makeApple();
  const { app, appleDeviceLinkStore, database } = await makeModuleApp(apple, { withGenerationTable: true });

  assert.equal((await linkDevice(app, MAC, await apple.token("apple-user-a", { aud: MAC_CLIENT_ID }))).status, 200);
  assert.deepEqual(await (await linkDevice(app, MAC, await apple.token("apple-user-b", { aud: MAC_CLIENT_ID }))).json(), { ok: true, linked: true });
  assert.equal(appleDeviceLinkStore.getAppleSub(MAC), "apple-user-b", "旧客户端保持无条件覆盖的旧行为");
  const row = database.db.prepare("SELECT COUNT(*) AS count FROM apple_device_link_generations").get();
  assert.equal(row.count, 0, "旧客户端写入不推进水位");

  assert.deepEqual(await (await unlinkDevice(app, MAC)).json(), { ok: true, linked: false });
  assert.equal(appleDeviceLinkStore.getAppleSub(MAC), null);
});

test("退化兼容：旧库没有代次表（迁移未执行）时带代次的请求按旧行为无条件写入", async () => {
  const apple = await makeApple();
  const { app, appleDeviceLinkStore, resolver, entitlementStore } = await makeModuleApp(apple, { withGenerationTable: false });
  entitlementStore.upsertVerified(IPHONE, plusPurchase("otid-a"));
  await linkDevice(app, IPHONE, await apple.token("apple-user-a"), generation(1));

  assert.equal((await linkDevice(app, SHARED_DEVICE, await apple.token("apple-user-a"), generation(1))).status, 200);
  assert.equal(resolver.resolve(SHARED_DEVICE).usageSubjectId, `purchase:${IPHONE}`);
  assert.equal((await unlinkDevice(app, SHARED_DEVICE, generation(2))).status, 200);
  assert.equal(resolver.resolve(SHARED_DEVICE).tier, "free");
  // 水位表不存在：解绑后迟到的旧代次绑定不会被拒，共享权益复活——
  // 这正是迁移必须落地的原因，如实记录为已知残余风险
  assert.equal((await linkDevice(app, SHARED_DEVICE, await apple.token("apple-user-a"), generation(1))).status, 200);
  assert.equal(appleDeviceLinkStore.getAppleSub(SHARED_DEVICE), "apple-user-a");
  assert.equal(resolver.resolve(SHARED_DEVICE).tier, "plus");
});

test("附带绑定（register-revocation-token）：缺设备会话只跳过不抛错，且可观测", async () => {
  const apple = await makeApple();
  const events = [];
  const database = createDatabase({ dbPath: ":memory:" });
  const service = createAppleDeviceLinkService({
    appleIdentityVerifier: apple.verifier,
    appleDeviceLinkStore: createAppleDeviceLinkStore(database.db),
    getDeviceId: async () => { throw new GatewayError("DEVICE_SESSION_REQUIRED", "Device session is required", 401); },
    observe: (event) => events.push(event),
  });
  const noHeaders = { req: { header: () => undefined } };

  // 未带设备会话的独立撤销登记调用：跳过附带绑定，永不抛错（不阻断合法的撤销凭证登记）
  assert.deepEqual(await service.linkIncidental(noHeaders, { sub: "apple-user-a", audience: IOS_CLIENT_ID }), { outcome: "skipped" });
  assert.deepEqual(events.map((event) => [event.method, event.action, event.result, event.reason]), [
    ["POST", APPLE_LINK_SOURCE.REVOCATION_INCIDENTAL, "skipped", "device_session_missing"],
  ]);
  assert.equal(createAppleDeviceLinkStore(database.db).getAppleSub(MAC), null);
});

test("附带绑定：正常路径写入，与其他写入口共用同一代次水位，不覆盖更新的登录", async () => {
  const apple = await makeApple();
  const database = createDatabase({ dbPath: ":memory:" });
  database.db.exec(APPLE_DEVICE_LINK_GENERATION_TABLE_DDL);
  const appleDeviceLinkStore = createAppleDeviceLinkStore(database.db);
  let generation = "5";
  const service = createAppleDeviceLinkService({
    appleIdentityVerifier: apple.verifier,
    appleDeviceLinkStore,
    getDeviceId: async () => MAC,
    // 请求头读取：带代次即视为新客户端的条件写入
    observe: () => {},
  });
  const context = () => ({ req: { header: (name) => (name === "x-holo-link-generation" ? generation : undefined) } });

  const identity = { sub: "apple-user-b", audience: IOS_CLIENT_ID };
  assert.deepEqual(await service.linkIncidental(context(), identity), { outcome: "linked" });
  assert.equal(appleDeviceLinkStore.getAppleSub(MAC), "apple-user-b");

  // 设备上已有更新的登录（代次 5）：旧代次 3 的附带绑定不得覆盖
  generation = "3";
  assert.deepEqual(await service.linkIncidental(context(), { sub: "apple-user-a", audience: IOS_CLIENT_ID }), { outcome: "stale" });
  assert.equal(appleDeviceLinkStore.getAppleSub(MAC), "apple-user-b");
  // 未验明的身份（无 sub）不写入
  assert.deepEqual(await service.linkIncidental(context(), { sub: "" }), { outcome: "skipped" });
});

test("观测计数：按方法、动作来源、结果、原因、版本聚合，可导出快照", async () => {
  const apple = await makeApple();
  const { app, service } = await makeModuleApp(apple, { withGenerationTable: true });
  const token = await apple.token("apple-user-a");
  const tags = { "x-holo-link-source": APPLE_LINK_SOURCE.RESUME, "x-holo-app-version": "1.2.4" };
  for (const value of [1, 2, 3]) {
    await linkDevice(app, MAC, token, { ...generation(value), ...tags });
  }
  // 旧代次重放 → stale；坏令牌 → rejected
  await linkDevice(app, MAC, token, { ...generation(1), ...tags });
  await linkDevice(app, MAC, "not-a-jwt", { ...generation(9), ...tags });
  await unlinkDevice(app, MAC, { ...generation(4), ...tags });

  assert.deepEqual(
    service.snapshotCounters().map(({ method, action, result, reason, appVersion, count }) =>
      ({ method, action, result, reason, appVersion, count })),
    [
      { method: "POST", action: "resume", result: "linked", reason: null, appVersion: "1.2.4", count: 3 },
      { method: "POST", action: "resume", result: "stale", reason: "stale_generation", appVersion: "1.2.4", count: 1 },
      { method: "POST", action: "resume", result: "rejected", reason: "apple_token_malformed", appVersion: "1.2.4", count: 1 },
      { method: "DELETE", action: "resume", result: "unlinked", reason: null, appVersion: "1.2.4", count: 1 },
    ],
  );
});

// ---------------------------------------------------------------------------
// 真实后端路由（AI1 已把 appleDeviceLinkService 接入 app.js）
// ---------------------------------------------------------------------------

test("B1-07 真实路由：A 的绑定晚于「退出 → B 登录」到达 → 409，设备最终属于 B", async () => {
  const apple = await makeApple();
  const tokenA = await apple.token("apple-user-a");
  const tokenB = await apple.token("apple-user-b");
  // 只让 A 的那张令牌在校验处挂起（网络上迟到的等价物）
  let releaseA;
  const gate = new Promise((resolve) => { releaseA = resolve; });
  const database = createDatabase({ dbPath: ":memory:" });   // 标准建库：迁移 34 已建出代次表
  const app = createApp({
    database,
    auth: { enforceAppAttest: false },
    appleIdentityVerifier: {
      async verify(token) {
        if (token === tokenA) await gate;
        return apple.verifier.verify(token);
      },
    },
  });
  const resolver = resolverFor(database);
  const generation = (value) => ({ "x-holo-link-generation": String(value) });

  const lateA = linkDevice(app, SHARED_DEVICE, tokenA, generation(1));
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal((await unlinkDevice(app, SHARED_DEVICE, generation(2))).status, 200);
  assert.equal((await linkDevice(app, SHARED_DEVICE, tokenB, generation(3))).status, 200);

  releaseA();
  const late = await lateA;
  assert.equal(late.status, 409, "迟到的旧代次写入被服务端拒绝");
  const body = await late.json();
  assert.equal(body.error.code, "APPLE_LINK_STALE");
  assert.equal(body.error.currentGeneration, 3);
  assert.equal(createAppleDeviceLinkStore(database.db).getAppleSub(SHARED_DEVICE), "apple-user-b", "最终绑定是当前授权账号");
  assert.equal(resolver.resolve(SHARED_DEVICE).usageSubjectId, `purchase:${SHARED_DEVICE}`);

  // 观测计数已挂在应用上（供 AI1 的指标导出）：POST = B 绑定成功 + A 迟到被拦；DELETE = 解绑成功
  const counters = app.appleDeviceLinkService.snapshotCounters()
    .map((item) => `${item.method} ${item.result}:${item.reason ?? ""}`)
    .sort();
  assert.deepEqual(counters, ["DELETE unlinked:", "POST linked:", "POST stale:stale_generation"]);
});

test("真实路由：公钥服务不可达 → 503 临时不可用；凭证被拒仍是 401；旧客户端请求头被忽略", async () => {
  const apple = await makeApple();
  const database = createDatabase({ dbPath: ":memory:" });
  const app = createApp({
    database,
    auth: { enforceAppAttest: false },
    appleIdentityVerifier: createAppleIdentityVerifier({
      clientIds: [IOS_CLIENT_ID, MAC_CLIENT_ID],
      jwksURL: "http://127.0.0.1:9/auth/keys",
      fetch: async () => { throw new TypeError("fetch failed"); },
    }),
  });
  const valid = await apple.token("apple-user-a", { aud: MAC_CLIENT_ID });
  const unavailable = await linkDevice(app, MAC, valid);
  assert.equal(unavailable.status, 503);
  assert.equal((await unavailable.json()).error.code, "APPLE_IDENTITY_UNAVAILABLE");
  assert.equal(createAppleDeviceLinkStore(database.db).getAppleSub(MAC), null, "临时不可用不放行");

  // 换成公钥正常：同一张合法令牌照常绑定；带不带新增请求头结果一致
  const healthy = createApp({
    database: createDatabase({ dbPath: ":memory:" }),
    auth: { enforceAppAttest: false },
    appleIdentityVerifier: apple.verifier,
  });
  const withHeaders = await linkDevice(healthy, MAC, valid, {
    "x-holo-link-generation": "4", "x-holo-link-source": "new_authorization", "x-holo-app-version": "1.2.4",
  });
  assert.equal(withHeaders.status, 200);
  assert.deepEqual(await withHeaders.json(), { ok: true, linked: true });
  const legacy = await linkDevice(healthy, MAC, await apple.token("apple-user-a", { aud: MAC_CLIENT_ID }));
  assert.equal(legacy.status, 200, "旧客户端（不带新请求头）照常绑定");

  // 过期凭证：公开协议不变
  const expired = await apple.token("apple-user-a", { aud: MAC_CLIENT_ID, ttlSeconds: 60 });
  apple.advanceTo(new Date("2026-12-19T00:30:00.000Z"));
  const rejected = await linkDevice(healthy, MAC, expired);
  assert.equal(rejected.status, 401);
  assert.deepEqual(await rejected.json(), { error: { code: "INVALID_APPLE_IDENTITY", message: "Apple 身份验证失败，请重新登录" } });
});

test("退出未解绑或读取代次落后时不授予共享，独立直购不受影响", async () => {
  const apple = await makeApple();
  const { app, receipt, database } = await makeLiveApp(apple);
  receipt.current = plusPurchase("otid-generation");
  await syncPurchase(app, IPHONE);
  await linkDevice(app, IPHONE, await apple.token("apple-user-a"));
  await linkDevice(app, MAC, await apple.token("apple-user-a", { aud: MAC_CLIENT_ID }), { "x-holo-link-generation": "7" });
  for (const [device, generation, expected] of [
    [MAC, "7", "shared"], [MAC, "0", null], [MAC, "6", null], [MAC, "invalid", null], [IPHONE, "0", "direct"],
  ]) {
    const response = await app.request("/v1/subscription/status", { headers: {
      "x-holo-device-id": device, "x-holo-sharing-generation": generation,
    } });
    assert.equal(response.headers.get("x-holo-plus-origin"), expected);
    assert.equal((await response.json()).isPlusActive, expected != null);
  }
  const isolated = resolverFor(database).resolve(MAC, 0);
  assert.equal(isolated.usageSubjectId, `purchase:${MAC}`);
  assert.equal(replayAccountSubject({ deviceId: MAC, entitlement: isolated,
    appleDeviceLinkStore: createAppleDeviceLinkStore(database.db), sharingGeneration: 0 }), `device:${MAC}`);
  assert.equal((await statusOf(app, MAC)).tier, "plus", "旧客户端无新头兼容");
});
