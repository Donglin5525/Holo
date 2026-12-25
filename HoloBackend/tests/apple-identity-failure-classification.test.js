// B1a（2026-12-19）：Apple 身份校验失败原因分类 + 绑定模块路由级行为。
//
// 背景：生产七天 12 次 POST /v1/auth/apple/link-device 全部 401，但服务端把
// 「设备会话问题」「凭证过期」「受众不符」「签名伪造」「Apple 公钥服务不可达」
// 压成同一个 INVALID_APPLE_IDENTITY，request_logs 又只存状态码——历史失败无法归因。
// 本文件证明：各失败原因现在可区分；取公钥故障被单列为「临时不可用」而不是「身份无效」；
// 且任何一种失败都不写绑定。
//
// 维护者：AI3。公开错误协议不变的部分见 apple-device-link-race-and-entitlement.test.js。
import assert from "node:assert/strict";
import { test } from "node:test";

import { Hono } from "hono";
import { SignJWT, exportJWK, generateKeyPair } from "jose";

import { createErrorResponse, GatewayError } from "../src/errors.js";
import {
  APPLE_IDENTITY_FAILURE,
  AppleIdentityError,
  createAppleIdentityVerifier,
} from "../src/auth/appleIdentityVerifier.js";
import { APPLE_DEVICE_LINK_GENERATION_TABLE_DDL, createAppleDeviceLinkStore } from "../src/auth/appleDeviceLinkStore.js";
import {
  APPLE_LINK_FAILURE_REASON,
  APPLE_LINK_SOURCE,
  createAppleDeviceLinkService,
} from "../src/auth/appleDeviceLinkService.js";
import { createDatabase } from "../src/db/database.js";
import { createDeviceSessionService } from "../src/auth/deviceSession.js";

const IOS_CLIENT_ID = "com.tangyuxuan.holo-app";
const MAC_CLIENT_ID = "com.tangyuxuan.holo-app.mac";
const LINK_PATH = "/v1/auth/apple/link-device";

async function makeAppleFixture() {
  const { privateKey, publicKey } = await generateKeyPair("RS256");
  const publicJwk = await exportJWK(publicKey);
  publicJwk.kid = "apple-test-key";
  publicJwk.alg = "RS256";
  // 可控时钟：verifier 的「现在」由此决定，过期判定不依赖真实时间
  let current = new Date("2026-12-19T00:00:00.000Z");
  const verifier = createAppleIdentityVerifier({
    clientIds: [IOS_CLIENT_ID, MAC_CLIENT_ID],
    jwks: { keys: [publicJwk] },
    now: () => current,
  });
  return {
    verifier,
    advanceTo(date) { current = date; },
    async issueToken({ sub = "apple-user-a", aud = IOS_CLIENT_ID, iss = "https://appleid.apple.com", kid = "apple-test-key", key = privateKey, ttlSeconds = 300 } = {}) {
      const iat = Math.floor(current.getTime() / 1000);
      return new SignJWT({ sub })
        .setProtectedHeader({ alg: "RS256", kid })
        .setIssuer(iss)
        .setAudience(aud)
        .setIssuedAt(iat)
        .setExpirationTime(iat + ttlSeconds)
        .sign(key);
    },
  };
}

// ---------------------------------------------------------------------------
// 校验器分类
// ---------------------------------------------------------------------------

test("校验器：六种失败的固定原因互不相同，且都抛 AppleIdentityError", async () => {
  const fixture = await makeAppleFixture();
  const { privateKey: forgedKey } = await generateKeyPair("RS256");
  // 起点签发：60 秒那张与 5 分钟有效的那几张
  const cases = {
    [APPLE_IDENTITY_FAILURE.TOKEN_MISSING]: "",
    [APPLE_IDENTITY_FAILURE.TOKEN_MALFORMED]: "not-a-jwt",
    [APPLE_IDENTITY_FAILURE.TOKEN_EXPIRED]: await fixture.issueToken({ ttlSeconds: 60 }),
    [APPLE_IDENTITY_FAILURE.AUDIENCE_MISMATCH]: await fixture.issueToken({ aud: "com.someone-else.app" }),
    [APPLE_IDENTITY_FAILURE.ISSUER_MISMATCH]: await fixture.issueToken({ iss: "https://evil.example" }),
    [APPLE_IDENTITY_FAILURE.SIGNATURE_INVALID]: await fixture.issueToken({ key: forgedKey }),
  };
  // 推进 90 秒：60 秒那张已过期，其余仍在有效期内——只有「过期」这一张因时间被拒
  fixture.advanceTo(new Date("2026-12-19T00:01:30.000Z"));

  const seen = new Set();
  for (const [expectedReason, token] of Object.entries(cases)) {
    let caught;
    try { await fixture.verifier.verify(token); } catch (error) { caught = error; }
    assert.ok(caught instanceof AppleIdentityError, `${expectedReason}: 应抛 AppleIdentityError，实际 ${caught?.constructor?.name}`);
    assert.equal(caught.reason, expectedReason);
    assert.equal(caught.isTransient, false, `${expectedReason} 不是临时故障`);
    seen.add(caught.reason);
  }
  assert.equal(seen.size, Object.keys(cases).length, "各失败原因必须互不相同");

  // 过期判定随可控时钟变化：60 秒的令牌在签发时合法，时钟推进 2 分钟后过期
  fixture.advanceTo(new Date("2026-12-19T00:01:30.000Z"));
  const shortLived = await fixture.issueToken({ ttlSeconds: 60 });
  await fixture.verifier.verify(shortLived);
  fixture.advanceTo(new Date("2026-12-19T00:03:30.000Z"));
  await assert.rejects(fixture.verifier.verify(shortLived), (error) => error.reason === APPLE_IDENTITY_FAILURE.TOKEN_EXPIRED);

  // kid 不在公钥集内 → 签名无效
  await assert.rejects(
    fixture.verifier.verify(await fixture.issueToken({ kid: "rotated-out-key" })),
    (error) => error.reason === APPLE_IDENTITY_FAILURE.SIGNATURE_INVALID,
  );
});

test("校验器：无 sub 的令牌被判 subject_missing，绝不放行", async () => {
  const { privateKey, publicKey } = await generateKeyPair("RS256");
  const publicJwk = await exportJWK(publicKey);
  Object.assign(publicJwk, { kid: "k", alg: "RS256" });
  const verifier = createAppleIdentityVerifier({ clientIds: [IOS_CLIENT_ID], jwks: { keys: [publicJwk] } });
  const token = await new SignJWT({})
    .setProtectedHeader({ alg: "RS256", kid: "k" })
    .setIssuer("https://appleid.apple.com").setAudience(IOS_CLIENT_ID)
    .setIssuedAt().setExpirationTime("5m").sign(privateKey);
  await assert.rejects(verifier.verify(token), (error) => error.reason === APPLE_IDENTITY_FAILURE.SUBJECT_MISSING);
});

test("校验器：取 Apple 公钥的三类故障都归 key_unavailable（临时故障），不是「身份无效」", async () => {
  const base = { clientIds: [IOS_CLIENT_ID], jwksURL: "http://127.0.0.1:9/auth/keys" };
  const attempts = {
    "抓取抛网络错误": createAppleIdentityVerifier({ ...base, fetch: async () => { throw new TypeError("fetch failed"); } }),
    "公钥端点返回 503": createAppleIdentityVerifier({ ...base, fetch: async () => new Response("unavailable", { status: 503 }) }),
    "公钥端点返回 200 但不是合法公钥集": createAppleIdentityVerifier({ ...base, fetch: async () => new Response("{}", { status: 200 }) }),
  };
  // 合法的令牌——证明被拒的原因是公钥服务，不是令牌本身
  const fixture = await makeAppleFixture();
  const validToken = await fixture.issueToken();

  for (const [label, verifier] of Object.entries(attempts)) {
    let caught;
    try { await verifier.verify(validToken); } catch (error) { caught = error; }
    assert.equal(caught?.reason, APPLE_IDENTITY_FAILURE.KEY_UNAVAILABLE, label);
    assert.equal(caught?.isTransient, true, `${label}：必须标记为临时故障`);
  }

  // 抓取包装没有破坏正常路径：公钥端点正常时，合法令牌照常通过、伪造签名仍判签名无效
  const { privateKey, publicKey } = await generateKeyPair("RS256");
  const jwk = Object.assign(await exportJWK(publicKey), { kid: "apple-test-key", alg: "RS256" });
  let fetchCount = 0;
  const healthy = createAppleIdentityVerifier({
    clientIds: [IOS_CLIENT_ID],
    jwksURL: "http://127.0.0.1:9/auth/keys",
    fetch: async () => {
      fetchCount += 1;
      return new Response(JSON.stringify({ keys: [jwk] }), { status: 200, headers: { "content-type": "application/json" } });
    },
  });
  const signWith = (key) => new SignJWT({ sub: "apple-user-a" })
    .setProtectedHeader({ alg: "RS256", kid: "apple-test-key" })
    .setIssuer("https://appleid.apple.com").setAudience(IOS_CLIENT_ID)
    .setIssuedAt().setExpirationTime("5m").sign(key);

  assert.equal((await healthy.verify(await signWith(privateKey))).sub, "apple-user-a");
  assert.equal((await healthy.verify(await signWith(privateKey))).sub, "apple-user-a", "第二次校验（公钥集缓存）照常通过");
  assert.equal(fetchCount, 1, "公钥集取一次后走缓存，包装不引入额外抓取");
  await assert.rejects(
    healthy.verify(await signWith((await generateKeyPair("RS256")).privateKey)),
    (error) => error.reason === APPLE_IDENTITY_FAILURE.SIGNATURE_INVALID && error.isTransient === false,
  );
});

// ---------------------------------------------------------------------------
// 绑定模块（路由级）
// ---------------------------------------------------------------------------

// 与 app.js getDeviceId 等价的准入实现（真源：src/app.js 的 getDeviceId）。
// app.js 路由体接入本模块后，本函数在测试里的角色由真实路由替代。
async function getDeviceIdLikeApp(context, { enforceDeviceSession, deviceSessionService }) {
  const deviceId = context.req.header("x-holo-device-id");
  if (deviceId) {
    if (enforceDeviceSession) {
      if (!deviceSessionService) throw new GatewayError("AUTH_UNAVAILABLE", "Device session secret is not configured", 503);
      const bearer = context.req.header("authorization");
      const token = bearer?.startsWith("Bearer ") ? bearer.slice("Bearer ".length) : null;
      if (!token) throw new GatewayError("DEVICE_SESSION_REQUIRED", "Device session is required", 401);
      let session;
      try { session = await deviceSessionService.verifySession(token); }
      catch { throw new GatewayError("INVALID_DEVICE_SESSION", "Device session is invalid or expired", 401); }
      if (session.sub !== deviceId) throw new GatewayError("DEVICE_SESSION_MISMATCH", "Device session does not match device id", 403);
    }
    return deviceId;
  }
  if (enforceDeviceSession) throw new GatewayError("DEVICE_SESSION_REQUIRED", "Device session is required", 401);
  return "debug-device";
}

async function readJsonLikeApp(context) {
  try { return await context.req.json(); } catch { throw new GatewayError("INVALID_JSON", "Request body must be valid JSON", 400); }
}

const SESSION_SECRET = "unit-test-apple-device-link-secret-0123456789";

function buildModuleApp({ verifier, observe, withGenerationTable = false, enforceDeviceSession = false, now }) {
  const database = createDatabase({ dbPath: ":memory:" });
  if (withGenerationTable) database.db.exec(APPLE_DEVICE_LINK_GENERATION_TABLE_DDL);
  const appleDeviceLinkStore = createAppleDeviceLinkStore(database.db);
  const deviceSessionService = enforceDeviceSession
    ? createDeviceSessionService({ secret: SESSION_SECRET, ...(now ? { now } : {}) })
    : null;
  const service = createAppleDeviceLinkService({
    appleIdentityVerifier: verifier,
    appleDeviceLinkStore,
    getDeviceId: (context) => getDeviceIdLikeApp(context, { enforceDeviceSession, deviceSessionService }),
    observe,
  });
  const app = new Hono();
  // 与 AI1 接入后的 app.js 路由体逐字等价
  app.post(LINK_PATH, async (context) => {
    try { return await service.handleLinkRequest(context, await readJsonLikeApp(context)); }
    catch (error) { return createErrorResponse(context, error); }
  });
  app.delete(LINK_PATH, async (context) => {
    try { return await service.handleUnlinkRequest(context); }
    catch (error) { return createErrorResponse(context, error); }
  });
  return { app, service, linkStore: appleDeviceLinkStore, database, deviceSessionService };
}

function postLink(app, identityToken, headers = {}) {
  return app.request(LINK_PATH, {
    method: "POST",
    headers: { "content-type": "application/json", ...headers },
    body: JSON.stringify({ identityToken }),
  });
}

test("模块：各失败原因可区分且不写绑定；公开协议保持 401 INVALID_APPLE_IDENTITY", async () => {
  const fixture = await makeAppleFixture();
  const events = [];
  const { app, linkStore } = buildModuleApp({ verifier: fixture.verifier, observe: (event) => events.push(event) });
  const deviceId = "11111111-1111-4111-8111-111111111111";
  const headers = { "x-holo-device-id": deviceId, "x-holo-link-source": APPLE_LINK_SOURCE.RESUME, "x-holo-app-version": "1.2.4" };

  fixture.advanceTo(new Date("2026-12-19T00:00:00.000Z"));
  const expiredToken = await fixture.issueToken({ ttlSeconds: 60 });
  // 其余令牌在起点签发、5 分钟有效；提交时把时钟推到它们仍有效、而第一张已过期的时刻
  const { privateKey: forgedKey } = await generateKeyPair("RS256");
  const attempts = [
    ["apple_token_expired", expiredToken],
    ["apple_audience_mismatch", await fixture.issueToken({ aud: "com.someone-else.app" })],
    ["apple_signature_invalid", await fixture.issueToken({ key: forgedKey })],
    ["apple_token_malformed", "not-a-jwt"],
    ["apple_token_missing", ""],
  ];
  fixture.advanceTo(new Date("2026-12-19T00:01:30.000Z"));

  for (const [expectedReason, token] of attempts) {
    const response = await postLink(app, token, headers);
    assert.equal(response.status, 401, expectedReason);
    const body = await response.json();
    // 公开协议不变：仍是原 code；原因不进响应
    assert.equal(body.error.code, "INVALID_APPLE_IDENTITY");
    assert.equal(body.error.reason, undefined, "失败原因只供内部统计，不下发");
    assert.equal(linkStore.getAppleSub(deviceId), null, `${expectedReason}：不得写绑定`);
  }

  const reasons = events.map((event) => event.reason);
  assert.deepEqual(reasons, attempts.map(([reason]) => reason), "观测原因逐个可区分");
  for (const event of events) {
    assert.equal(event.method, "POST");
    assert.equal(event.action, "resume");
    assert.equal(event.result, "rejected");
    assert.equal(event.appVersion, "1.2.4");
    // 日志最小化：事件里只有低基数标签
    const text = JSON.stringify(event);
    for (const [, token] of attempts) {
      if (token.length > 12) assert.equal(text.includes(token), false, "观测事件不得含原始凭证");
    }
    assert.equal(text.includes(deviceId), false, "观测事件不得含完整设备号");
  }
});

test("模块：取公钥暂不可用 → 503 APPLE_IDENTITY_UNAVAILABLE，不放行、不写绑定", async () => {
  const fixture = await makeAppleFixture();
  const validToken = await fixture.issueToken();
  const events = [];
  const { app, linkStore } = buildModuleApp({
    verifier: createAppleIdentityVerifier({
      clientIds: [IOS_CLIENT_ID],
      jwksURL: "http://127.0.0.1:9/auth/keys",
      fetch: async () => { throw new TypeError("fetch failed"); },
    }),
    observe: (event) => events.push(event),
  });
  const deviceId = "22222222-2222-4222-8222-222222222222";
  const response = await postLink(app, validToken, { "x-holo-device-id": deviceId, "x-holo-link-source": APPLE_LINK_SOURCE.NEW_AUTHORIZATION });
  assert.equal(response.status, 503);
  assert.equal((await response.json()).error.code, "APPLE_IDENTITY_UNAVAILABLE");
  assert.equal(linkStore.getAppleSub(deviceId), null);
  assert.deepEqual(
    { result: events[0].result, reason: events[0].reason },
    { result: "unavailable", reason: APPLE_LINK_FAILURE_REASON.APPLE_KEY_UNAVAILABLE },
  );
});

test("模块：合法新授权 → 200 {ok:true,linked:true}，动作来源与版本进入观测", async () => {
  const fixture = await makeAppleFixture();
  const events = [];
  const { app, linkStore } = buildModuleApp({ verifier: fixture.verifier, observe: (event) => events.push(event) });
  const deviceId = "33333333-3333-4333-8333-333333333333";
  const response = await postLink(app, await fixture.issueToken(), {
    "x-holo-device-id": deviceId,
    "x-holo-link-source": APPLE_LINK_SOURCE.NEW_AUTHORIZATION,
    "x-holo-app-version": "1.2.4",
  });
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { ok: true, linked: true });
  assert.equal(linkStore.getAppleSub(deviceId), "apple-user-a");
  assert.deepEqual(events, [{ method: "POST", action: "new_authorization", result: "linked", appVersion: "1.2.4" }]);
});

test("模块：未知动作来源归 unknown；非法版本头归 unknown，不落任意字符串", async () => {
  const fixture = await makeAppleFixture();
  const events = [];
  const { app } = buildModuleApp({ verifier: fixture.verifier, observe: (event) => events.push(event) });
  await postLink(app, await fixture.issueToken(), {
    "x-holo-device-id": "44444444-4444-4444-8444-444444444444",
    "x-holo-link-source": "guessed-by-timing",
    "x-holo-app-version": "1.2.4; DROP TABLE; user@example.com",
  });
  assert.equal(events[0].action, APPLE_LINK_SOURCE.UNKNOWN);
  assert.equal(events[0].appVersion, "unknown");
});

test("模块：设备会话拒绝沿用现有协议并进入观测", async () => {
  const fixture = await makeAppleFixture();
  const events = [];
  const clock = { now: new Date("2026-12-19T00:00:00.000Z") };
  const { app, deviceSessionService, linkStore } = buildModuleApp({
    verifier: fixture.verifier,
    observe: (event) => events.push(event),
    enforceDeviceSession: true,
    now: () => clock.now,
  });
  const deviceId = "55555555-5555-4555-8555-555555555555";
  const token = await fixture.issueToken();

  // 缺失
  let response = await postLink(app, token, { "x-holo-device-id": deviceId });
  assert.equal(response.status, 401);
  assert.equal((await response.json()).error.code, "DEVICE_SESSION_REQUIRED");

  // 伪造（非服务端签发）
  response = await postLink(app, token, { "x-holo-device-id": deviceId, authorization: "Bearer not-a-device-session" });
  assert.equal(response.status, 401);
  assert.equal((await response.json()).error.code, "INVALID_DEVICE_SESSION");

  // 有效会话（直接用服务层签发，等价于 /v1/auth/device/session）
  const { generateKeyPairSync, sign: cryptoSign } = await import("node:crypto");
  const { bindingPayload } = await import("../src/auth/deviceSession.js");
  const { privateKey, publicKey } = generateKeyPairSync("ed25519");
  const { challenge } = deviceSessionService.issueChallenge();
  const session = await deviceSessionService.issueSession({
    deviceId,
    publicKey: publicKey.export({ type: "spki", format: "der" }).subarray(-32).toString("base64"),
    signature: cryptoSign(null, Buffer.from(bindingPayload(deviceId, challenge), "utf8"), privateKey).toString("base64"),
    challenge,
  });
  // 主体不符：会话属于别的设备
  response = await postLink(app, token, { "x-holo-device-id": "66666666-6666-4666-8666-666666666666", authorization: `Bearer ${session}` });
  assert.equal(response.status, 403);
  assert.equal((await response.json()).error.code, "DEVICE_SESSION_MISMATCH");
  assert.equal(linkStore.getAppleSub("66666666-6666-4666-8666-666666666666"), null, "主体不符不得绑定");

  // 同一会话到期后失效
  clock.now = new Date("2026-12-21T00:00:00.000Z");
  response = await postLink(app, token, { "x-holo-device-id": deviceId, authorization: `Bearer ${session}` });
  assert.equal(response.status, 401);
  assert.equal((await response.json()).error.code, "INVALID_DEVICE_SESSION");

  assert.deepEqual(events.map((event) => [event.result, event.reason]), [
    ["rejected", "device_session_missing"],
    ["rejected", "device_session_invalid"],
    ["rejected", "device_session_mismatch"],
    ["rejected", "device_session_invalid"],
  ]);
  assert.equal(linkStore.getAppleSub(deviceId), null, "设备会话被拒时 Apple 令牌从未被采信");
});

// ---------------------------------------------------------------------------
// 跨端夹具防漂移
// ---------------------------------------------------------------------------

test("夹具防漂移：Swift 契约测试解码的后端响应与当前模块输出逐条一致", async () => {
  const { readFileSync } = await import("node:fs");
  const fixture = JSON.parse(readFileSync(new URL("./fixtures/apple-device-link-responses.json", import.meta.url), "utf8"));
  const apple = await makeAppleFixture();
  const deviceId = "77777777-7777-4777-8777-777777777777";
  const plainHeaders = { "x-holo-device-id": deviceId };
  const capture = async (response) => ({ status: response.status, body: await response.text() });

  // 各场景用与导出脚本等价的输入重放；响应体不依赖密钥、账号等测试夹具细节
  const replay = {
    linked_success: async () => plain.then(async (a) => postLink(a.app, await apple.issueToken(), plainHeaders)),
    unlinked_success: async () => plain.then(async (a) => a.app.request(LINK_PATH, { method: "DELETE", headers: plainHeaders })),
    identity_rejected_expired: async () => {
      apple.advanceTo(new Date("2026-12-19T00:00:00.000Z"));
      const expired = await apple.issueToken({ ttlSeconds: 60 });
      apple.advanceTo(new Date("2026-12-19T00:30:00.000Z"));
      return plain.then(async (a) => postLink(a.app, expired, plainHeaders));
    },
    identity_rejected_audience: async () => plain.then(async (a) => postLink(a.app, await apple.issueToken({ aud: "com.someone-else.app" }), plainHeaders)),
    identity_rejected_malformed: async () => plain.then(async (a) => postLink(a.app, "not-a-jwt", plainHeaders)),
    key_unavailable: async () => unavailable.then(async (a) => postLink(a.app, await apple.issueToken(), plainHeaders)),
    link_stale: async () => {
      await plain.then(async (a) => postLink(a.app, await apple.issueToken(), { ...plainHeaders, "x-holo-link-generation": "3" }));
      return plain.then(async (a) => postLink(a.app, await apple.issueToken(), { ...plainHeaders, "x-holo-link-generation": "1" }));
    },
    device_session_required: async () => enforced.then(async (a) => postLink(a.app, await apple.issueToken(), { "x-holo-device-id": deviceId })),
    device_session_invalid: async () => enforced.then(async (a) => postLink(a.app, await apple.issueToken(), { "x-holo-device-id": deviceId, authorization: "Bearer forged" })),
    device_session_mismatch: async () => enforced.then(async (a) => postLink(a.app, await apple.issueToken(), { "x-holo-device-id": deviceId, authorization: `Bearer ${sessionToken}` })),
  };

  // 三套应用：普通 / 公钥不可达 / 强制设备会话
  const plain = Promise.resolve(buildModuleApp({ verifier: apple.verifier, withGenerationTable: true }));
  const unavailable = Promise.resolve(buildModuleApp({
    verifier: createAppleIdentityVerifier({
      clientIds: [IOS_CLIENT_ID], jwksURL: "http://127.0.0.1:9/auth/keys",
      fetch: async () => { throw new TypeError("fetch failed"); },
    }),
    withGenerationTable: true,
  }));
  const clock = { now: new Date("2026-12-19T00:00:00.000Z") };
  const enforcedContext = buildModuleApp({ verifier: apple.verifier, withGenerationTable: true, enforceDeviceSession: true, now: () => clock.now });
  const enforced = Promise.resolve(enforcedContext);
  const { generateKeyPairSync, sign: cryptoSign } = await import("node:crypto");
  const { bindingPayload } = await import("../src/auth/deviceSession.js");
  const { privateKey, publicKey } = generateKeyPairSync("ed25519");
  const { challenge } = enforcedContext.deviceSessionService.issueChallenge();
  const sessionToken = await enforcedContext.deviceSessionService.issueSession({
    deviceId: "88888888-8888-4888-8888-888888888888",
    publicKey: publicKey.export({ type: "spki", format: "der" }).subarray(-32).toString("base64"),
    signature: cryptoSign(null, Buffer.from(bindingPayload("88888888-8888-4888-8888-888888888888", challenge), "utf8"), privateKey).toString("base64"),
    challenge,
  });

  assert.equal(fixture.responses.length, Object.keys(replay).length, "夹具场景数与重放表一致（新增夹具须同步补重放）");
  for (const expected of fixture.responses) {
    const response = await replay[expected.name]();
    assert.deepEqual(await capture(response), { status: expected.status, body: expected.body }, `夹具 ${expected.name} 与后端当前输出不一致——请重新运行 node scripts/export-apple-device-link-fixtures.mjs`);
  }
});
