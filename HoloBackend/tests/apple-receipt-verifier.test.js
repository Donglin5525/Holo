import assert from "node:assert/strict";
import { test } from "node:test";

import { appleVerifierPreflight, createAppleReceiptVerifier } from "../src/subscription/appleReceiptVerifier.js";

const PLUS_MONTHLY = "com.tangyuxuan.holo.plus.monthly";
const EXPIRES_MS = 1758000000000;
const REVOKED_MS = 1757000000000;

function decodedTransaction(overrides = {}) {
  return {
    transactionId: "10000001",
    originalTransactionId: "10000000",
    bundleId: "com.tangyuxuan.holo-app",
    productId: PLUS_MONTHLY,
    environment: "Production",
    expiresDate: EXPIRES_MS,
    revocationDate: null,
    ...overrides,
  };
}

/** 离线验签注入：按 JWS 字符串返回预置解码结果；未命中视为验签失败（模拟真实验签拒绝）。 */
function makeVerifierFactory(byEnvironment) {
  return (environment) => ({
    async verifyAndDecodeTransaction(jws) {
      const decoded = byEnvironment[environment]?.[jws];
      if (!decoded) throw new Error("VERIFICATION_FAILURE");
      return decoded;
    },
  });
}

/** 在线对账注入：environment → client；getTransactionInfo 返回苹果签名串或抛 httpStatusCode 错误。 */
function makeClientFactory(byEnvironment) {
  return () => (environment) => byEnvironment[environment];
}

async function assertGatewayError(promise, code, status) {
  await assert.rejects(promise, (error) => {
    assert.equal(error.code, code);
    assert.equal(error.status, status);
    return true;
  });
}

// —— disabled / test 模式 ——

test("disabled：一切交易 503，绝不装作成功", async () => {
  const verifier = createAppleReceiptVerifier({ appleVerificationMode: "disabled" });
  await assertGatewayError(verifier.verify({}), "SUBSCRIPTION_VERIFICATION_UNAVAILABLE", 503);
});

test("未配置模式默认 disabled", async () => {
  const verifier = createAppleReceiptVerifier({});
  await assertGatewayError(verifier.verify({}), "SUBSCRIPTION_VERIFICATION_UNAVAILABLE", 503);
});

test("test 模式：合成交易通过并映射权益", async () => {
  const verifier = createAppleReceiptVerifier({ appleVerificationMode: "test" });
  const verified = await verifier.verify({
    productId: PLUS_MONTHLY,
    signedTransactionInfo: "test-valid",
    transactionId: "t1",
    originalTransactionId: "t0",
    expiresAt: "2026-10-01T00:00:00.000Z",
  });
  assert.equal(verified.tier, "plus");
  assert.equal(verified.productId, PLUS_MONTHLY);
  assert.equal(verified.revokedAt, null);
});

test("test 模式：非 Plus 商品 400、字面量不符 401、缺过期时间 400", async () => {
  const verifier = createAppleReceiptVerifier({ appleVerificationMode: "test" });
  await assertGatewayError(
    verifier.verify({ productId: "com.other.app", signedTransactionInfo: "test-valid", expiresAt: "2026-10-01T00:00:00.000Z" }),
    "INVALID_PRODUCT_ID",
    400,
  );
  await assertGatewayError(
    verifier.verify({ productId: PLUS_MONTHLY, signedTransactionInfo: "forged", expiresAt: "2026-10-01T00:00:00.000Z" }),
    "INVALID_TRANSACTION",
    401,
  );
  await assertGatewayError(
    verifier.verify({ productId: PLUS_MONTHLY, signedTransactionInfo: "test-valid" }),
    "INVALID_TRANSACTION",
    400,
  );
});

// —— production 模式（注入假验签器/假 API client）——

const DEVICE_JWS = "device-jws";
const AUTHORITATIVE_JWS = "authoritative-jws";

function productionConfig(overrides = {}) {
  return {
    appleVerificationMode: "production",
    apple: { bundleId: "com.tangyuxuan.holo-app", appAppleId: 6770199832, ...overrides },
  };
}

test("production：离线验签+在线对账成功，映射过期时间与撤销字段", async () => {
  const authoritative = decodedTransaction();
  const verifier = createAppleReceiptVerifier(productionConfig(), {
    makeVerifier: makeVerifierFactory({
      Production: { [DEVICE_JWS]: decodedTransaction(), [AUTHORITATIVE_JWS]: authoritative },
    }),
    makeClient: makeClientFactory({
      Production: { async getTransactionInfo(id) { return { signedTransactionInfo: AUTHORITATIVE_JWS }; } },
    }),
  });

  const verified = await verifier.verify({ signedTransactionInfo: DEVICE_JWS });
  assert.equal(verified.tier, "plus");
  assert.equal(verified.productId, PLUS_MONTHLY);
  assert.equal(verified.originalTransactionId, "10000000");
  assert.equal(verified.latestTransactionId, "10000001");
  assert.equal(verified.environment, "Production");
  assert.equal(verified.expiresAt, new Date(EXPIRES_MS).toISOString());
  assert.equal(verified.revokedAt, null);
});

test("production：对账查得撤销→revokedAt 落库（entitlementStore 据此判非 Plus）", async () => {
  const verifier = createAppleReceiptVerifier(productionConfig(), {
    makeVerifier: makeVerifierFactory({
      Production: {
        [DEVICE_JWS]: decodedTransaction(),
        [AUTHORITATIVE_JWS]: decodedTransaction({ revocationDate: REVOKED_MS }),
      },
    }),
    makeClient: makeClientFactory({
      Production: { async getTransactionInfo() { return { signedTransactionInfo: AUTHORITATIVE_JWS }; } },
    }),
  });

  const verified = await verifier.verify({ signedTransactionInfo: DEVICE_JWS });
  assert.equal(verified.revokedAt, new Date(REVOKED_MS).toISOString());
});

test("production：Production 查不到回落 Sandbox（TestFlight/审核购买）", async () => {
  const sandboxTx = decodedTransaction({ environment: "Sandbox" });
  const verifier = createAppleReceiptVerifier(productionConfig(), {
    makeVerifier: makeVerifierFactory({
      Production: { [DEVICE_JWS]: decodedTransaction() },
      Sandbox: { [AUTHORITATIVE_JWS]: sandboxTx },
    }),
    makeClient: makeClientFactory({
      Production: { async getTransactionInfo() { throw { httpStatusCode: 404 }; } },
      Sandbox: { async getTransactionInfo() { return { signedTransactionInfo: AUTHORITATIVE_JWS }; } },
    }),
  });

  const verified = await verifier.verify({ signedTransactionInfo: DEVICE_JWS });
  assert.equal(verified.environment, "Sandbox");
});

test("production：两个环境都查不到→401 拒绝", async () => {
  const verifier = createAppleReceiptVerifier(productionConfig(), {
    makeVerifier: makeVerifierFactory({
      Production: { [DEVICE_JWS]: decodedTransaction() },
    }),
    makeClient: makeClientFactory({
      Production: { async getTransactionInfo() { throw { httpStatusCode: 404 }; } },
      Sandbox: { async getTransactionInfo() { throw { httpStatusCode: 404 }; } },
    }),
  });

  await assertGatewayError(verifier.verify({ signedTransactionInfo: DEVICE_JWS }), "INVALID_TRANSACTION", 401);
});

test("production：对账通道故障→按离线验签结果放行（不拒绝刚完成的真实购买）", async () => {
  const verifier = createAppleReceiptVerifier(productionConfig(), {
    makeVerifier: makeVerifierFactory({
      Production: { [DEVICE_JWS]: decodedTransaction() },
    }),
    makeClient: makeClientFactory({
      Production: { async getTransactionInfo() { throw { httpStatusCode: 503 }; } },
    }),
  });

  const verified = await verifier.verify({ signedTransactionInfo: DEVICE_JWS });
  assert.equal(verified.tier, "plus");
  assert.equal(verified.expiresAt, new Date(EXPIRES_MS).toISOString());
});

test("production：沙盒签名的交易走 Sandbox 验签", async () => {
  const sandboxDeviceJws = "sandbox-device-jws";
  const verifier = createAppleReceiptVerifier(productionConfig(), {
    makeVerifier: makeVerifierFactory({
      Production: {},
      Sandbox: { [sandboxDeviceJws]: decodedTransaction({ environment: "Sandbox" }), [AUTHORITATIVE_JWS]: decodedTransaction({ environment: "Sandbox" }) },
    }),
    makeClient: makeClientFactory({
      Sandbox: { async getTransactionInfo() { return { signedTransactionInfo: AUTHORITATIVE_JWS }; } },
    }),
  });

  const verified = await verifier.verify({ signedTransactionInfo: sandboxDeviceJws });
  assert.equal(verified.environment, "Sandbox");
});

test("production：非 Plus 商品 400；验签不过 401；缺 signedTransactionInfo 400", async () => {
  const verifier = createAppleReceiptVerifier(productionConfig(), {
    makeVerifier: makeVerifierFactory({
      Production: { [DEVICE_JWS]: decodedTransaction({ productId: "com.other.product" }) },
    }),
    makeClient: makeClientFactory({ Production: { async getTransactionInfo() { throw new Error("should not be called"); } } }),
  });
  await assertGatewayError(verifier.verify({ signedTransactionInfo: DEVICE_JWS }), "INVALID_PRODUCT_ID", 400);

  const badSignVerifier = createAppleReceiptVerifier(productionConfig(), {
    makeVerifier: makeVerifierFactory({ Production: {} }),
    makeClient: makeClientFactory({ Production: { async getTransactionInfo() { throw new Error("x"); } } }),
  });
  await assertGatewayError(badSignVerifier.verify({ signedTransactionInfo: "forged-jws" }), "INVALID_TRANSACTION", 401);

  await assertGatewayError(verifier.verify({}), "INVALID_TRANSACTION", 400);
});

test("production：苹果凭据缺失→503（部署配置错误不应伪装成交易问题）", async () => {
  // 离线验签可过（注入假验签器），但不注入 makeClient：真实路径走到
  // buildConfiguredClientFactory，凭据缺失必须以 503 暴露配置问题
  const verifier = createAppleReceiptVerifier(productionConfig(), {
    makeVerifier: makeVerifierFactory({
      Production: { [DEVICE_JWS]: decodedTransaction() },
    }),
  });
  await assertGatewayError(verifier.verify({ signedTransactionInfo: DEVICE_JWS }), "SUBSCRIPTION_VERIFICATION_UNAVAILABLE", 503);
});

test("production：支持配置 Mac bundleId 并拒绝未授权 bundleId", async () => {
  const macPayload = Buffer.from(JSON.stringify({ bundleId: "com.tangyuxuan.holo-app.mac" })).toString("base64url");
  const macJws = `eyJhbGciOiJFUzI1NiJ9.${macPayload}.sig`;
  const otherPayload = Buffer.from(JSON.stringify({ bundleId: "com.example.untrusted" })).toString("base64url");
  const otherJws = `eyJhbGciOiJFUzI1NiJ9.${otherPayload}.sig`;

  const seenClientBundles = [];
  const verifier = createAppleReceiptVerifier(
    productionConfig({ bundleIds: ["com.tangyuxuan.holo-app", "com.tangyuxuan.holo-app.mac"], macAppAppleId: 6780000001 }),
    {
      makeVerifier: (environment, bundleId) => ({
        async verifyAndDecodeTransaction(jws) {
          if (environment === "Production" && bundleId === "com.tangyuxuan.holo-app.mac" && jws === macJws) {
            return decodedTransaction({ bundleId: "com.tangyuxuan.holo-app.mac" });
          }
          throw new Error("VERIFICATION_FAILURE");
        },
      }),
      makeClient: () => (environment, bundleId) => ({
        async getTransactionInfo() {
          seenClientBundles.push(`${bundleId}:${environment}`);
          return { signedTransactionInfo: macJws };
        },
      }),
    },
  );

  const verified = await verifier.verify({ signedTransactionInfo: macJws });
  assert.equal(verified.tier, "plus");
  assert.deepEqual(seenClientBundles, ["com.tangyuxuan.holo-app.mac:Production"]);

  await assertGatewayError(
    verifier.verify({ signedTransactionInfo: otherJws }),
    "INVALID_TRANSACTION",
    401,
  );
});

// —— Mac 正式验签器缺数字编号（Holo Mac 首发 B01）——

/** payload 声明所属应用的合成 JWS（签名无效，只用于让验证器选对 bundleId 分支） */
function jwsClaimingBundle(bundleId) {
  const payload = Buffer.from(JSON.stringify({ bundleId })).toString("base64url");
  return `eyJhbGciOiJFUzI1NiJ9.${payload}.sig`;
}

const MAC_JWS = jwsClaimingBundle("com.tangyuxuan.holo-app.mac");
const MAC_BUNDLE_ID = "com.tangyuxuan.holo-app.mac";

/** 只在指定环境验签通过的注入：模拟真实苹果库「沙盒验签器拒绝正式票据」的行为 */
function strictVerifierFactory(byEnvironment) {
  return (environment, bundleId) => ({
    async verifyAndDecodeTransaction(jws) {
      const decoded = byEnvironment[`${bundleId}:${environment}`]?.[jws];
      if (!decoded) throw new Error("VERIFICATION_FAILURE");
      return decoded;
    },
  });
}

test("Mac 缺数字编号 + 沙盒票据：沙盒验签器不需要编号，照常放行（审核/TestFlight 不受配置缺失影响）", async () => {
  const verifier = createAppleReceiptVerifier(
    productionConfig({ bundleIds: ["com.tangyuxuan.holo-app", MAC_BUNDLE_ID] }),
    {
      makeVerifier: strictVerifierFactory({
        [`${MAC_BUNDLE_ID}:Sandbox`]: { [MAC_JWS]: decodedTransaction({ bundleId: MAC_BUNDLE_ID, environment: "Sandbox" }) },
      }),
      makeClient: makeClientFactory({
        Sandbox: { async getTransactionInfo() { return { signedTransactionInfo: MAC_JWS }; } },
      }),
    },
  );

  const verified = await verifier.verify({ signedTransactionInfo: MAC_JWS });
  assert.equal(verified.tier, "plus");
  assert.equal(verified.environment, "Sandbox");
});

test("Mac 缺数字编号 + 正式票据：报 503 配置缺失并标明平台，而不是伪装成 401 票据无效", async () => {
  const verifier = createAppleReceiptVerifier(
    productionConfig({ bundleIds: ["com.tangyuxuan.holo-app", MAC_BUNDLE_ID] }),
    {
      // 正式票据只有 Production 验签器能验；缺编号时它根本不会被构造，沙盒验签器又因环境不符拒绝
      makeVerifier: strictVerifierFactory({
        [`${MAC_BUNDLE_ID}:Production`]: { [MAC_JWS]: decodedTransaction({ bundleId: MAC_BUNDLE_ID }) },
      }),
    },
  );

  await assert.rejects(verifier.verify({ signedTransactionInfo: MAC_JWS }), (error) => {
    assert.equal(error.code, "SUBSCRIPTION_VERIFICATION_UNAVAILABLE");
    assert.equal(error.status, 503);
    assert.equal(error.details?.platform, "mac");
    assert.equal(error.details?.reason, "APP_APPLE_ID_MISSING");
    return true;
  });
});

test("缺编号明确告警且不破坏另一平台：Mac 缺编号时 iOS 正式票据仍正常验单", async () => {
  const iosJws = jwsClaimingBundle("com.tangyuxuan.holo-app");
  const verifier = createAppleReceiptVerifier(
    productionConfig({ bundleIds: ["com.tangyuxuan.holo-app", MAC_BUNDLE_ID] }),
    {
      makeVerifier: strictVerifierFactory({
        ["com.tangyuxuan.holo-app:Production"]: { [iosJws]: decodedTransaction(), [AUTHORITATIVE_JWS]: decodedTransaction() },
      }),
      makeClient: makeClientFactory({
        Production: { async getTransactionInfo() { return { signedTransactionInfo: AUTHORITATIVE_JWS }; } },
      }),
    },
  );

  const verified = await verifier.verify({ signedTransactionInfo: iosJws });
  assert.equal(verified.tier, "plus");
  assert.equal(verified.environment, "Production");

  await assert.rejects(verifier.verify({ signedTransactionInfo: MAC_JWS }), (error) => {
    assert.equal(error.code, "SUBSCRIPTION_VERIFICATION_UNAVAILABLE");
    assert.equal(error.details?.platform, "mac");
    return true;
  });
});

test("iOS 缺数字编号同理报 503（platform=ios），不静默回落沙盒验签器", async () => {
  const iosJws = jwsClaimingBundle("com.tangyuxuan.holo-app");
  const verifier = createAppleReceiptVerifier(
    productionConfig({ appAppleId: 0, bundleIds: ["com.tangyuxuan.holo-app"] }),
    {
      makeVerifier: strictVerifierFactory({}),
    },
  );

  await assert.rejects(verifier.verify({ signedTransactionInfo: iosJws }), (error) => {
    assert.equal(error.code, "SUBSCRIPTION_VERIFICATION_UNAVAILABLE");
    assert.equal(error.details?.platform, "ios");
    return true;
  });
});

test("缺编号不误报：未授权 bundleId 仍 401；payload 不可读的多候选票据仍 401", async () => {
  const verifier = createAppleReceiptVerifier(
    productionConfig({ bundleIds: ["com.tangyuxuan.holo-app", MAC_BUNDLE_ID] }),
    { makeVerifier: strictVerifierFactory({}) },
  );

  await assertGatewayError(
    verifier.verify({ signedTransactionInfo: jwsClaimingBundle("com.example.untrusted") }),
    "INVALID_TRANSACTION",
    401,
  );
  await assertGatewayError(
    verifier.verify({ signedTransactionInfo: "not-a-jws" }),
    "INVALID_TRANSACTION",
    401,
  );
});

test("预检：production 模式逐应用报告正式验签器是否就绪；非 production 返回空清单", () => {
  const result = appleVerifierPreflight({
    appleVerificationMode: "production",
    apple: { bundleId: "com.tangyuxuan.holo-app", appAppleId: 6770199832, macAppAppleId: "0" },
  });
  assert.equal(result.mode, "production");
  assert.deepEqual(
    result.apps.map(({ bundleId, productionVerifierReady }) => ({ bundleId, productionVerifierReady })),
    [
      { bundleId: "com.tangyuxuan.holo-app", productionVerifierReady: true },
      { bundleId: MAC_BUNDLE_ID, productionVerifierReady: false },
    ],
  );

  const disabled = appleVerifierPreflight({ appleVerificationMode: "disabled" });
  assert.equal(disabled.mode, "disabled");
  assert.deepEqual(disabled.apps, []);
});

test("真实苹果库负测：Mac 缺编号时不构造正式验签器，正式票据得到 503 而非未捕获异常", async () => {
  // 不注入 makeVerifier：走真实 SignedDataVerifier。合成 JWS 签名无效，沙盒验签器必拒；
  // 关键断言是「缺编号的 Production 验签器不会把苹果库的构造异常漏到外面」
  const verifier = createAppleReceiptVerifier({
    appleVerificationMode: "production",
    apple: { bundleIds: ["com.tangyuxuan.holo-app", MAC_BUNDLE_ID], appAppleId: 6770199832 },
  });

  await assert.rejects(verifier.verify({ signedTransactionInfo: MAC_JWS }), (error) => {
    assert.equal(error.code, "SUBSCRIPTION_VERIFICATION_UNAVAILABLE");
    assert.equal(error.details?.platform, "mac");
    return true;
  });
});
