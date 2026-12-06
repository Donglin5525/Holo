import assert from "node:assert/strict";
import { test } from "node:test";

import { SignJWT, exportJWK, generateKeyPair } from "jose";

import { createApp } from "../src/app.js";
import { createAppleIdentityVerifier } from "../src/auth/appleIdentityVerifier.js";
import { createDatabase } from "../src/db/database.js";

const PLUS_MONTHLY = "com.tangyuxuan.holo.plus.monthly";
const FUTURE_ISO = new Date(Date.now() + 30 * 24 * 3600 * 1000).toISOString();

async function makeAppleAuthFixture() {
  const { privateKey, publicKey } = await generateKeyPair("RS256");
  const publicJwk = await exportJWK(publicKey);
  publicJwk.kid = "apple-cross-device-key";
  publicJwk.alg = "RS256";

  const appleIdentityVerifier = createAppleIdentityVerifier({
    clientIds: ["com.tangyuxuan.holo-app", "com.tangyuxuan.holo-app.mac"],
    jwks: { keys: [publicJwk] },
  });

  async function issueIdentityToken({ sub = "apple-user-1", aud = "com.tangyuxuan.holo-app" } = {}) {
    return new SignJWT({ sub })
      .setProtectedHeader({ alg: "RS256", kid: "apple-cross-device-key" })
      .setIssuer("https://appleid.apple.com")
      .setAudience(aud)
      .setIssuedAt()
      .setExpirationTime("5m")
      .sign(privateKey);
  }

  return { appleIdentityVerifier, issueIdentityToken };
}

test("同一 Apple ID 登录的 iPhone 与 Mac 共享 Plus 会员权益且解绑后恢复免费", async () => {
  const { appleIdentityVerifier, issueIdentityToken } = await makeAppleAuthFixture();
  const database = createDatabase({ dbPath: ":memory:" });
  const app = createApp({
    database,
    auth: { enforceAppAttest: false },
    appleIdentityVerifier,
    appleReceiptVerifier: {
      async verify() {
        return {
          tier: "plus",
          productId: PLUS_MONTHLY,
          originalTransactionId: "otid-shared-1",
          latestTransactionId: "tid-shared-1",
          environment: "Production",
          expiresAt: FUTURE_ISO,
          revokedAt: null,
        };
      },
    },
  });

  // 1. iPhone 端内购并关联 Apple 账号
  const iosSync = await app.request("/v1/subscription/sync", {
    method: "POST",
    headers: { "content-type": "application/json", "x-holo-device-id": "iphone-device-1" },
    body: JSON.stringify({ productId: PLUS_MONTHLY, signedTransactionInfo: "ios-jws" }),
  });
  assert.equal(iosSync.status, 200);
  assert.equal((await iosSync.json()).tier, "plus");

  const iosToken = await issueIdentityToken({ sub: "apple-user-1", aud: "com.tangyuxuan.holo-app" });
  const iosLink = await app.request("/v1/auth/apple/link-device", {
    method: "POST",
    headers: { "content-type": "application/json", "x-holo-device-id": "iphone-device-1" },
    body: JSON.stringify({ identityToken: iosToken }),
  });
  assert.equal(iosLink.status, 200);
  assert.deepEqual(await iosLink.json(), { ok: true, linked: true });

  // 2. Mac 端未直接购买前，默认是 free
  const macBefore = await app.request("/v1/subscription/status", {
    headers: { "x-holo-device-id": "mac-device-1" },
  });
  assert.equal(macBefore.status, 200);
  assert.equal((await macBefore.json()).tier, "free");

  // 3. Mac 端使用同一 Apple ID 关联设备后，自动获得 Plus 权益
  const macToken = await issueIdentityToken({ sub: "apple-user-1", aud: "com.tangyuxuan.holo-app.mac" });
  const macLink = await app.request("/v1/auth/apple/link-device", {
    method: "POST",
    headers: { "content-type": "application/json", "x-holo-device-id": "mac-device-1" },
    body: JSON.stringify({ identityToken: macToken }),
  });
  assert.equal(macLink.status, 200);
  assert.deepEqual(await macLink.json(), { ok: true, linked: true });

  const macAfter = await app.request("/v1/subscription/status", {
    headers: { "x-holo-device-id": "mac-device-1" },
  });
  assert.equal(macAfter.status, 200);
  const macAfterJson = await macAfter.json();
  assert.equal(macAfterJson.tier, "plus");
  assert.equal(macAfterJson.isPlusActive, true);
  assert.equal(macAfterJson.productId, PLUS_MONTHLY);

  // 4. 其他未关联该 Apple ID 的设备仍为 free
  const stranger = await app.request("/v1/subscription/status", {
    headers: { "x-holo-device-id": "stranger-device" },
  });
  assert.equal(stranger.status, 200);
  assert.equal((await stranger.json()).tier, "free");

  // 5. Mac 退出 Apple 登录解绑后恢复为 free，iPhone 仍保留 Plus
  const macUnlink = await app.request("/v1/auth/apple/link-device", {
    method: "DELETE",
    headers: { "x-holo-device-id": "mac-device-1" },
  });
  assert.equal(macUnlink.status, 200);
  assert.deepEqual(await macUnlink.json(), { ok: true, linked: false });

  const macRevoked = await app.request("/v1/subscription/status", {
    headers: { "x-holo-device-id": "mac-device-1" },
  });
  assert.equal((await macRevoked.json()).tier, "free");

  const iosStillPlus = await app.request("/v1/subscription/status", {
    headers: { "x-holo-device-id": "iphone-device-1" },
  });
  assert.equal((await iosStillPlus.json()).tier, "plus");
});
